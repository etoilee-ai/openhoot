import Darwin
import Foundation
import LightweightCodeRequirements
import OpenHootContracts
import Security
import Synchronization

/// A single-use app-server process. All blocking I/O and WAV packaging run off
/// the main actor. Cancellation, timeout, and a complete reply race for one result.
final class AstraWordReviewerProcess: Sendable {
    typealias Review = DictationTranscript.AstraReview
    private struct State {
        var started = false
        var launched = false
        var payload: (pcm: Data, transcript: String)?
        var completion: CheckedContinuation<Review, Never>?
        var deadline: Task<Void, Error>?
        var finished: Review.Failure?
    }

    private let process = Process()
    private let state = Mutex(State())
    private let submitted = DispatchSemaphore(value: 0)
    private let mark: @Sendable (String) -> Void

    init(mark: @escaping @Sendable (String) -> Void = { _ in }) {
        self.mark = mark
    }

    func prepare() {
        let start = state.withLock {
            guard !$0.started, $0.finished == nil else { return false }
            $0.started = true
            // A live capture can run for a minute plus local recognition and editor checks.
            if $0.completion == nil { $0.deadline = deadline(seconds: 120, idle: true) }
            return true
        }
        guard start else { return }
        mark("prepare")
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            do {
                try exchange()
            } catch let failure as Review.Failure {
                finish(Review(failure: failure))
            } catch {
                finish(Review(failure: .client))
            }
        }
    }

    func run(pcm: Data, transcript: String, completion: CheckedContinuation<Review, Never>) {
        let failure = state.withLock { state -> Review.Failure? in
            if let failure = state.finished { return failure }
            guard state.completion == nil else { return .unavailable }
            state.payload = (pcm, transcript)
            state.completion = completion
            state.deadline?.cancel()
            state.deadline = deadline(seconds: 20, idle: false)
            return nil
        }
        if let failure { return completion.resume(returning: .init(failure: failure)) }
        prepare()
        submitted.signal()
    }

    private func deadline(seconds: Int, idle: Bool) -> Task<Void, Error> {
        Task { [weak self] in
            try await Task.sleep(for: .seconds(seconds))
            self?.finish(.init(failure: .timeout), idle: idle)
        }
    }

    func cancel() { finish(Review(failure: .unavailable)) }

    private func finish(_ result: Review, idle: Bool = false) {
        let end = state.withLock { state -> (Bool, CheckedContinuation<Review, Never>?)? in
            guard state.finished == nil, !idle || state.completion == nil else { return nil }
            state.finished = result.failure ?? .unavailable
            state.deadline?.cancel()
            state.deadline = nil
            state.payload = nil
            defer { state.completion = nil }
            return (state.launched, state.completion)
        }
        guard let (launched, completion) = end else { return }
        submitted.signal()
        if launched { DispatchQueue.global(qos: .userInitiated).async { [self] in stop() } }
        completion?.resume(returning: result)
    }

    private func stop() {
        guard process.isRunning else { return }
        process.terminate()
        // A stalled child could otherwise keep the worker blocked on the pipe.
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func exchange() throws {
        guard state.withLock({ $0.finished == nil }) else { return }
        let workspace = FileManager.default.temporaryDirectory.appending(
            path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: workspace, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: workspace) }
        let input = Pipe()
        let output = Pipe()
        let (binary, requirement) = try Self.cli()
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
        guard state.withLock({ $0.finished == nil }) else { return }
        try process.run()
        let active = state.withLock {
            $0.launched = true
            return $0.finished == nil
        }
        mark("launch")
        let stdin = input.fileHandleForWriting
        let stdout = output.fileHandleForReading
        _ = fcntl(stdin.fileDescriptor, F_SETNOSIGPIPE, 1)
        defer {
            try? stdin.close()
            try? stdout.close()
            if !active || state.withLock({ $0.finished == nil }) { stop() }
            process.waitUntilExit()
        }
        guard active else { return }
        var buffer = Data()
        var exchange = AstraWordReviewExchange(
            send: { [self] frame in
                var data = try JSONSerialization.data(withJSONObject: frame, options: .withoutEscapingSlashes)
                data.append(10)
                guard state.withLock({ $0.finished == nil }) else { throw CancellationError() }
                try stdin.write(contentsOf: data)
            },
            read: {
                // A userMessage echo can contain the entire inline WAV.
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
                    guard buffer.count <= 4 * 1024 * 1024 else { throw Review.Failure.client }
                }
                guard let end,
                    let frame = try JSONSerialization.jsonObject(with: buffer[..<end]) as? [String: Any]
                else { throw Review.Failure.client }
                buffer.removeSubrange(...end)
                return frame
            }, mark: mark)
        try exchange.prepare()
        // The worker alone waits. The main actor only signals it on review or cancellation.
        submitted.wait()
        guard
            let payload = state.withLock({ state in
                defer { state.payload = nil }
                return state.payload
            })
        else { return }
        // Reap the short-lived process after returning the verified reply to the editor.
        finish(try exchange.review(pcm: payload.pcm, transcript: payload.transcript))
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
        let requirement = try LaunchCodeRequirement.allOf {
            SigningIdentifier("codex")
            TeamIdentifier("2DC432GLL2")
            ValidationCategory(.developerID)
        }
        let rule = try OnDiskCodeRequirement(requirement)
        for candidate in candidates {
            let file = candidate.resolvingSymlinksInPath()
            var code: SecStaticCode?
            guard FileManager.default.isExecutableFile(atPath: file.path),
                SecStaticCodeCreateWithPath(file as CFURL, [], &code) == errSecSuccess, let code
            else { continue }
            let result = SecStaticCodeCheckValidityWithOnDiskRequirement(code: code, flags: [], requirement: rule)
            if result.signatureIsValid, result.requirementMatched { return (file, requirement) }
        }
        throw Review.Failure.client
    }
}
