import Darwin
import Foundation
import LightweightCodeRequirements
import Synchronization

/// One ephemeral Claude Code session per recording. The alias is resolved by
/// the installed client against the models available on the current account.
@MainActor
final class ClaudePolisher {
    private let session = ClaudePolishPipe()
    private var prepared = false
    private var submitted = false

    deinit { session.cancel() }

    static func availableModel() async -> String? {
        let session = ClaudePolishPipe()
        defer { session.cancel() }
        session.prepare()
        return await session.ready() ? "Claude Haiku" : nil
    }

    func prepare() {
        guard !prepared else { return }
        prepared = true
        session.prepare()
    }

    func cancel() { session.cancel() }

    func polish(raw: String, context: [String], terms: [String]) async -> LunaPolishResult? {
        guard !submitted else { return nil }
        submitted = true
        defer { cancel() }
        guard !Task.isCancelled, terms.count <= 20,
            AstraWordReviewExchange.validTextInput(raw, context, terms)
        else { return nil }

        prepare()
        return await session.polish(raw: raw, context: context, terms: terms)
    }
}

enum ClaudePolishProtocol {
    typealias Frame = [String: Any]

    static let arguments = [
        "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
        "--safe-mode", "--restricted", "--tools", "", "--strict-mcp-config", "--disable-slash-commands",
        "--no-session-persistence", "--no-chrome", "--permission-mode", "dontAsk", "--max-turns", "1",
        "--model", "haiku", "--system-prompt", AstraWordReviewExchange.polishInstructions,
        "--settings", #"{"disableAllHooks":true,"alwaysThinkingEnabled":false}"#,
    ]

    static func environment(_ input: [String: String]) -> [String: String] {
        let allowed = ["HOME", "TMPDIR", "USER", "LOGNAME", "LANG", "LC_ALL"]
        var env = input.filter { allowed.contains($0.key) }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        for name in ["AUTO_MEMORY", "CLAUDE_MDS", "ATTACHMENTS", "NONESSENTIAL_TRAFFIC", "NONSTREAMING_FALLBACK"] {
            env["CLAUDE_CODE_DISABLE_" + name] = "1"
        }
        env["DISABLE_AUTOUPDATER"] = "1"
        env["MAX_THINKING_TOKENS"] = "0"
        return env
    }

    static var initialize: Frame {
        ["type": "control_request", "request_id": "init", "request": ["subtype": "initialize"]]
    }

    /// Validate the same process that will receive the transcript. Never
    /// forward credentials or copy the SDK's account details into diagnostics.
    static func authorized(_ frame: Frame) -> Bool {
        guard frame["type"] as? String == "control_response",
            let response = frame["response"] as? Frame, response["request_id"] as? String == "init",
            response["subtype"] as? String == "success", let info = response["response"] as? Frame,
            let account = info["account"] as? Frame, account["apiProvider"] as? String == "firstParty",
            let plan = account["subscriptionType"] as? String,
            ["pro", "max", "team", "enterprise"].contains(where: {
                plan.lowercased() == $0 || plan.lowercased() == "claude " + $0
            }),
            account["apiKeySource"] == nil || account["apiKeySource"] is NSNull
                || account["apiKeySource"] as? String == "none",
            account["tokenSource"] == nil || account["tokenSource"] is NSNull
                || account["tokenSource"] as? String == "claude.ai",
            let models = info["models"] as? [Frame]
        else { return false }
        return models.contains { ($0["value"] as? String).map(haiku) == true }
    }

    private static func haiku(_ model: String) -> Bool {
        model == "haiku" || model.hasPrefix("claude-haiku-")
    }

    static func request(raw: String, context: [String], terms: [String]) throws -> Frame {
        let data = try JSONSerialization.data(
            withJSONObject: ["raw": raw, "context": context, "terms": terms] as Frame,
            options: [.sortedKeys, .withoutEscapingSlashes])
        return ["type": "user", "message": ["role": "user", "content": String(decoding: data, as: UTF8.self)]]
    }

    static func result(_ frame: Frame) -> LunaPolishResult? {
        guard frame["type"] as? String == "result", frame["subtype"] as? String == "success",
            let error = frame["is_error"] as? NSNumber, CFGetTypeID(error) == CFBooleanGetTypeID(),
            !error.boolValue, let reply = frame["result"] as? String,
            let usage = frame["modelUsage"] as? Frame, !usage.isEmpty, usage.keys.allSatisfy(haiku)
        else { return nil }
        return try? AstraWordReviewExchange.parsePolish(reply)
    }
}

/// Blocking pipe IO stays on one worker. Cancelling closes the streams even
/// when the CLI has stalled or initialization is racing with a new recording.
private final class ClaudePolishPipe: Sendable {
    private struct State {
        var cancelled = false
        var running = false
        var request: Data?
    }
    private let state = Mutex(State())
    private let process = Process()
    private let submit = DispatchSemaphore(value: 0)
    private let startup = AsyncStream<Bool>.makeStream()
    private let response = AsyncStream<LunaPolishResult>.makeStream()

    func prepare() {
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            defer { cancel() }
            try? exchange()
        }
    }

    func ready() async -> Bool {
        await withTaskCancellationHandler {
            let deadline = timeout()
            defer { deadline.cancel() }
            for await value in startup.stream { return value && !Task.isCancelled }
            return false
        } onCancel: {
            self.cancel()
        }
    }

    func polish(raw: String, context: [String], terms: [String]) async -> LunaPolishResult? {
        await withTaskCancellationHandler {
            let deadline = timeout()
            defer { deadline.cancel() }
            guard !Task.isCancelled,
                let frame = try? ClaudePolishProtocol.request(raw: raw, context: context, terms: terms),
                let data = try? JSONSerialization.data(withJSONObject: frame)
            else { return nil }
            state.withLock { $0.request = data }
            submit.signal()
            for await value in response.stream { return Task.isCancelled ? nil : value }
            return nil
        } onCancel: {
            self.cancel()
        }
    }

    private func timeout() -> Task<Void, Error> {
        Task {
            try await Task.sleep(for: .seconds(8))
            cancel()
        }
    }

    func cancel() {
        let stop = state.withLock {
            guard !$0.cancelled else { return false }
            $0.cancelled = true
            $0.request = nil
            return $0.running
        }
        startup.continuation.finish()
        response.continuation.finish()
        submit.signal()
        if stop { DispatchQueue.global().async { [self] in terminate() } }
    }

    private func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        DispatchQueue.global().asyncAfter(deadline: .now() + 1) { [process] in
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func exchange() throws {
        guard !state.withLock({ $0.cancelled }), let (file, requirement) = try Self.executable() else { return }
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = Pipe()
        let output = Pipe()
        process.currentDirectoryURL = folder
        process.executableURL = file
        process.launchRequirement = requirement
        process.arguments = ClaudePolishProtocol.arguments
        process.environment = ClaudePolishProtocol.environment(ProcessInfo.processInfo.environment)
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard !state.withLock({ $0.cancelled }) else { return }
        try process.run()
        let active = state.withLock {
            $0.running = true
            return !$0.cancelled
        }
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        defer {
            try? writer.close()
            try? reader.close()
            if !active || !state.withLock({ $0.cancelled }) { terminate() }
            process.waitUntilExit()
        }
        guard active, fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { return }
        var buffer = Data()
        func next() throws -> ClaudePolishProtocol.Frame {
            while buffer.firstIndex(of: 10) == nil {
                var bytes = [UInt8](repeating: 0, count: 65536)
                let count = bytes.withUnsafeMutableBytes {
                    Darwin.read(reader.fileDescriptor, $0.baseAddress, $0.count)
                }
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw CancellationError() }
                buffer.append(contentsOf: bytes.prefix(count))
                guard buffer.count <= 4 * 1024 * 1024 else { throw CancellationError() }
            }
            guard let end = buffer.firstIndex(of: 10),
                let frame = try JSONSerialization.jsonObject(with: buffer[..<end]) as? ClaudePolishProtocol.Frame
            else { throw CancellationError() }
            buffer.removeSubrange(...end)
            return frame
        }
        try writer.write(
            contentsOf: JSONSerialization.data(withJSONObject: ClaudePolishProtocol.initialize) + Data([10]))
        while true {
            let frame = try next()
            if frame["type"] as? String == "system" { continue }
            guard ClaudePolishProtocol.authorized(frame) else { return }
            break
        }
        startup.continuation.yield(true)
        submit.wait()
        guard let data = state.withLock({ $0.cancelled ? nil : $0.request }) else { return }
        try writer.write(contentsOf: data + Data([10]))
        while true {
            let frame = try next()
            switch frame["type"] as? String {
            case "result":
                if let draft = ClaudePolishProtocol.result(frame) { response.continuation.yield(draft) }
                return
            case "system", "assistant", "rate_limit_event", "stream_event": continue
            default: return
            }
        }
    }

    /// Restrict discovery to Claude Desktop's two CLI layouts and standard
    /// native installations. Never start an unsigned shell wrapper from PATH.
    private static func executable() throws -> (URL, LaunchCodeRequirement)? {
        let manager = FileManager.default
        let home = manager.homeDirectoryForCurrentUser
        let root = home.appending(path: "Library/Application Support/Claude")
        func children(_ directory: URL) -> [URL] {
            let items = try? manager.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: .skipsHiddenFiles)
            return (items ?? []).filter {
                let info = try? $0.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                return info?.isDirectory == true && info?.isSymbolicLink == false
            }
        }
        let slots = children(root.appending(path: "claude-code-fixed"))
        let versions = children(root.appending(path: "claude-code")).flatMap(children)
        let desktop = (slots + versions).compactMap { directory -> (URL, String)? in
            let contents = directory.appending(path: "claude.app/Contents")
            guard let data = try? Data(contentsOf: contents.appending(path: "Info.plist")),
                let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                let version = info["CFBundleShortVersionString"] as? String
            else { return nil }
            return (contents.appending(path: "MacOS/claude"), version)
        }.sorted { $0.1.compare($1.1, options: .numeric) == .orderedDescending }
        let standard = [
            home.appending(path: ".local/bin/claude"), URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
        ]
        for candidate in desktop.map({ $0.0 }) + standard {
            let file = candidate.resolvingSymlinksInPath()
            if let requirement = SubscriptionCLI.claude.verifiedRequirement(for: file) {
                return (file, requirement)
            }
        }
        return nil
    }
}
