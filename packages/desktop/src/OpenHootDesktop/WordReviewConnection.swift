import Darwin
import Foundation
import LightweightCodeRequirements
import OpenHootContracts
import Synchronization

/// The protocol and its read buffer live exclusively on the serial queue.
/// Cancellation can interrupt a blocked read from another queue. The lifecycle
/// mutex binds that interrupt to one borrower and the write lock protects stdio.
final class WordReviewConnection: @unchecked Sendable {
    typealias Exchange = AstraWordReviewExchange
    typealias Review = DictationTranscript.AstraReview
    typealias Frame = Exchange.Frame
    private let process = Process()
    private let role: Exchange.Role
    private let resident: Bool
    private let queue: DispatchQueue
    private let writer = Mutex<FileHandle?>(nil)
    private let state = Mutex(Lifecycle())
    private struct Lifecycle {
        var stopped = false
        var launched = false
        var borrower: UUID?
        var abort: (@Sendable () -> Void)?
        var cancelled = false
        var turn: WordReviewTurn?
    }

    // Only touched by the serial queue.
    private var exchange: Exchange?
    private var privacy: DictationReviewPrivacy?
    private var trace: (@Sendable (String) -> Void)?

    init(role: Exchange.Role, resident: Bool) {
        self.role = role
        self.resident = resident
        queue = DispatchQueue(label: "OpenHoot.wordReview.\(role)", qos: role == .learning ? .utility : .userInitiated)
    }

    var stopped: Bool { state.withLock { $0.stopped } }

    func claim(_ id: UUID, abort: @escaping @Sendable () -> Void) -> Bool {
        state.withLock {
            guard !$0.stopped, $0.borrower == nil else { return false }
            $0.borrower = id
            $0.cancelled = false
            $0.abort = abort
            return true
        }
    }

    func prepare() {
        queue.async { [self] in
            do {
                try setup { if exchange == nil { try launch() } }
            } catch { stop() }
        }
    }

    func use(
        _ id: UUID, privacy: DictationReviewPrivacy, mark: @escaping @Sendable (String) -> Void,
        failure: @escaping @Sendable (Review.Failure) -> Void,
        request: @escaping @Sendable (inout Exchange) throws -> Void
    ) {
        queue.async { [self] in
            trace = mark
            self.privacy = privacy
            defer {
                trace = nil
                self.privacy = nil
            }
            do {
                try setup {
                    if exchange == nil {
                        try launch()
                    } else {
                        try exchange?.revalidate()
                        mark("resident")
                    }
                }
                guard var session = exchange, !stopped else { throw Review.Failure.unavailable }
                exchange = nil
                do {
                    try request(&session)
                } catch is CancellationError where state.withLock({ $0.borrower == id && $0.cancelled }) {
                    // The interrupt completed. Any partial reply is discarded by the exchange.
                }
                trace = nil
                guard resident, !stopped else { return stop() }
                state.withLock { $0.turn = nil }
                try setup {
                    try session.retire()
                    try session.prepare()
                }
                exchange = session
                state.withLock {
                    $0.abort = nil
                    $0.borrower = nil
                    $0.cancelled = false
                }
            } catch {
                failure(error as? Review.Failure ?? .client)
                stop()
            }
        }
    }

    // Only bound an active handshake. Never time out an idle process or a recording.
    private func setup(_ operation: () throws -> Void) throws {
        guard !stopped else { throw Review.Failure.unavailable }
        let deadline = Task { [weak self] in
            try await Task.sleep(for: .seconds(15))
            self?.stop()
        }
        defer { deadline.cancel() }
        try operation()
    }

    func cancel(_ id: UUID) {
        let needsCancellation = state.withLock {
            guard !$0.stopped, $0.borrower == id else { return false }
            $0.cancelled = true
            return !resident || $0.turn != nil
        }
        guard needsCancellation else { return }
        guard resident else { return stop() }
        DispatchQueue.global(qos: .userInitiated).async { [self] in interrupt(id) }
        // A stalled turn must not monopolize the process. A new capture
        // gets a clean process on a broken connection, never a replay.
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [weak self] in
            self?.stop(ifStalled: id)
        }
    }

    private func interrupt(_ id: UUID) {
        do {
            try writer.withLock { stdin in
                let frame = state.withLock { life -> Frame? in
                    guard !life.stopped, life.borrower == id, life.cancelled else { return nil }
                    return life.turn?.interrupt()
                }
                guard let frame, let stdin else { return }
                try stdin.write(contentsOf: try JSONSerialization.data(withJSONObject: frame) + Data([10]))
            }
        } catch { stop(ifStalled: id) }
    }

    func stop(ifStalled id: UUID? = nil) {
        let end = state.withLock { life -> (Bool, (@Sendable () -> Void)?)? in
            guard !life.stopped else { return nil }
            if let id, life.borrower != id || life.turn == nil || !life.cancelled { return nil }
            life.stopped = true
            defer { life.abort = nil }
            return (life.launched, life.abort)
        }
        guard let (launched, abort) = end else { return }
        abort?()
        if launched { terminate() }
    }

    private func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func launch() throws {
        let workspace = FileManager.default.temporaryDirectory.appending(
            path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var running = false
        defer { if !running { try? FileManager.default.removeItem(at: workspace) } }
        let input = Pipe()
        let output = Pipe()
        let (binary, requirement) = try Self.cli()
        trace?("verified")
        process.executableURL = binary
        process.launchRequirement = requirement
        process.currentDirectoryURL = workspace
        process.environment = Self.environment()
        process.arguments = [
            "app-server", "--stdio", "--forced-login-method", "chatgpt", "--log-dir", workspace.path,
            "-c", "web_search=\"disabled\"", "-c", "features.multi_agent=false", "-c", "features.hooks=false",
            "-c", "features.memories=false", "-c", "history.persistence=\"none\"", "-c", "notify=[]",
            "-c", "analytics.enabled=false", "-c", "otel.log_user_prompt=false",
        ]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            self?.stop()
            try? FileManager.default.removeItem(at: workspace)
        }
        guard !stopped else { throw CancellationError() }
        try process.run()
        running = true
        guard
            state.withLock({
                $0.launched = true
                return !$0.stopped
            })
        else {
            terminate()
            throw CancellationError()
        }
        trace?("launch")
        let stdin = input.fileHandleForWriting
        let stdout = output.fileHandleForReading
        _ = fcntl(stdin.fileDescriptor, F_SETNOSIGPIPE, 1)
        writer.withLock { $0 = stdin }
        var buffer = Data()
        let envelopeBytes = 4 * 1024 * 1024
        var frameLimit = envelopeBytes
        var session = Exchange(
            role: role,
            send: { [weak self] frame in
                guard let self else { throw CancellationError() }
                let options: JSONSerialization.WritingOptions =
                    self.role == .luna ? [.sortedKeys, .withoutEscapingSlashes] : .withoutEscapingSlashes
                var data = try JSONSerialization.data(withJSONObject: frame, options: options)
                data.append(10)
                // Bound the echoed request, including audio, per turn.
                frameLimit = data.count + envelopeBytes
                try self.writer.withLock { _ in
                    try self.state.withLock { life in
                        guard !life.stopped else { throw CancellationError() }
                        if frame["method"] as? String == "turn/start" {
                            guard !life.cancelled, life.borrower != nil else { throw CancellationError() }
                            // Recheck after connection setup and PCM encoding, just before writing the turn.
                            guard let privacy = self.privacy else { throw CancellationError() }
                            life.turn = try WordReviewTurn(start: frame, privacy: privacy)
                        }
                    }
                    try stdin.write(contentsOf: data)
                }
            },
            read: { [weak self] in
                guard let self else { throw CancellationError() }
                let frame = try Self.read(stdout, buffer: &buffer, limit: frameLimit)
                let cancelled = self.state.withLock { life -> UUID? in
                    life.turn?.observe(frame)
                    return life.cancelled && life.turn?.canInterrupt == true ? life.borrower : nil
                }
                if let cancelled { self.interrupt(cancelled) }
                return frame
            }, mark: { [weak self] in self?.trace?($0) })
        try session.prepare()
        exchange = session
    }

    private static func read(_ stdout: FileHandle, buffer: inout Data, limit: Int) throws -> Frame {
        var end = buffer.firstIndex(of: 10)
        while end == nil {
            var chunk = [UInt8](repeating: 0, count: 65536)
            let n = chunk.withUnsafeMutableBytes {
                Darwin.read(stdout.fileDescriptor, $0.baseAddress, $0.count)
            }
            if n < 0, errno == EINTR { continue }
            guard n > 0 else { throw Review.Failure.client }
            let offset = buffer.endIndex
            buffer.append(contentsOf: chunk.prefix(n))
            end = buffer[offset...].firstIndex(of: 10)
            guard buffer.count <= limit else { throw Review.Failure.client }
        }
        guard let end, let frame = try JSONSerialization.jsonObject(with: buffer[..<end]) as? Frame else {
            throw Review.Failure.client
        }
        buffer.removeSubrange(...end)
        if buffer.isEmpty { buffer = Data() }
        return frame
    }

    private static func environment() -> [String: String] {
        let allowed = [
            "HOME", "TMPDIR", "USER", "LOGNAME", "LANG", "LC_ALL", "CODEX_HOME",
            "HTTPS_PROXY", "HTTP_PROXY", "ALL_PROXY", "NO_PROXY",
        ]
        var env = ProcessInfo.processInfo.environment.filter { allowed.contains($0.key) }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        return env
    }

    /// Match OpenHoot's bundled CLI lookup order and publisher requirement.
    /// Never send dictation to a shell script or an unverified PATH entry.
    private static func cli() throws -> (URL, LaunchCodeRequirement) {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let applications = [URL(fileURLWithPath: "/Applications"), home.appending(path: "Applications")]
        let entries = ["codex-cli/CodexCLI.app/Contents/MacOS/codex", "codex-cli/bin/codex", "codex"]
        var candidates = applications.flatMap { root in
            ["ChatGPT.app", "Codex.app"].flatMap { name in
                entries.map { root.appending(path: "\(name)/Contents/Resources/\($0)") }
            }
        }
        let paths = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        candidates += (paths + ["/opt/homebrew/bin", "/usr/local/bin"]).filter { $0.hasPrefix("/") }
            .map { URL(fileURLWithPath: $0).appending(path: "codex") }
        for candidate in candidates {
            let file = candidate.resolvingSymlinksInPath()
            if let requirement = SubscriptionCLI.codex.verifiedRequirement(for: file) {
                return (file, requirement)
            }
        }
        throw Review.Failure.client
    }
}

/// An interrupt can only target the exact turn acknowledged on this connection.
/// No audio, draft text or model output is retained here.
struct WordReviewTurn {
    typealias Frame = AstraWordReviewExchange.Frame
    private let thread: String
    private let requestID: Int
    private var turn: String?
    private var interrupted = false

    init(start frame: Frame, privacy: DictationReviewPrivacy) throws {
        guard privacy.allowsReview() else { throw DictationTranscript.AstraReview.Failure.unavailable }
        guard let params = frame["params"] as? Frame, let thread = params["threadId"] as? String,
            let request = frame["id"] as? Int
        else { throw DictationTranscript.AstraReview.Failure.client }
        self.thread = thread
        requestID = request
    }

    mutating func observe(_ frame: Frame) {
        guard turn == nil, frame["method"] == nil, frame["id"] as? Int == requestID,
            let result = frame["result"] as? Frame, let acknowledged = result["turn"] as? Frame,
            let id = acknowledged["id"] as? String, !id.isEmpty
        else { return }
        turn = id
    }

    var canInterrupt: Bool { turn != nil && !interrupted }

    mutating func interrupt() -> Frame? {
        guard let turn, !interrupted else { return nil }
        interrupted = true
        return ["method": "turn/interrupt", "id": -1, "params": ["threadId": thread, "turnId": turn]]
    }
}
