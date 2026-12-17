import AppKit
import OpenHootContracts

@testable import OpenHootDesktop

/// Manually invoked only. The benchmark never forwards an arbitrary desktop context.
@MainActor
final class NativeBench {
    enum Failure: Error {
        case unavailable, invalidCatalog, lostWindow, missingEvent, missedClick
    }

    private let child = Process()
    private let commands = Pipe()
    private let events = Pipe()
    private let server: SkydiveDesktopServer
    private var reader: Task<Void, Never>?
    private var activation: NSObjectProtocol?
    private var windowID: String?
    private var shown = 0
    private var held = false
    private var final: String?
    private var requested = 0
    private(set) var times = [Double]()
    private(set) var intervals = [Double]()
    private(set) var wrong = 0
    private(set) var early = 0
    private(set) var catalog = Data()
    var onContext: ((SkydiveScreenContext?) -> Void)?
    var done: Bool { final != nil }
    var missed: Int { max(0, requested - times.count) }
    var summary: String {
        final ?? "Incomplete. \(times.count) correct, \(wrong) wrong (\(early) early), \(missed) missed."
    }

    init(root: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)) {
        let cli = root.appending(path: "output/OpenHoot.app/Contents/MacOS/agent-desktop")
        server = SkydiveDesktopServer(client: SkydiveMCPClient(executable: cli))
        child.executableURL = root.appending(
            path: "output/skydive-native-bench/OpenHootReactionLab.app/Contents/MacOS/OpenHootReactionLab")
        child.standardInput = commands
        child.standardOutput = events
    }

    private var inFront: Bool {
        guard child.isRunning,
            NSWorkspace.shared.frontmostApplication?.processIdentifier == child.processIdentifier,
            let front = SkydiveLiveFrames.front(), front.pid == child.processIdentifier
        else { return false }
        return windowID == "w-\(front.id)"
    }

    var context: SkydiveScreenContext? {
        guard inFront, let value = server.live.current, value.bundle == "org.openhoot.ReactionLab" else { return nil }
        return value
    }

    func begin(rounds: Int, seed: UInt64, dynamic: Bool = false) async throws -> SkydiveScreenContext {
        guard (1...1000).contains(rounds), reader == nil else { throw Failure.unavailable }
        requested = rounds
        child.arguments = ["--rounds", String(rounds), "--seed", String(seed)] + (dynamic ? ["--dynamic"] : [])
        try child.run()
        reader = Task { [weak self, events] in
            do {
                for try await line in events.fileHandleForReading.bytes.lines {
                    guard let self, !Task.isCancelled,
                        let event = try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any]
                    else { return }
                    switch event["event"] as? String {
                    case "ready" where event["pid"] as? Int32 == child.processIdentifier:
                        windowID = event["window_id"] as? String
                    case "shown":
                        shown += 1
                        held = false
                    case "held": held = true
                    case "hit":
                        if event["correct"] as? Bool == true, let ms = event["ms"] as? Double {
                            times.append(ms)
                            if let interval = event["interval_ms"] as? Double { intervals.append(interval) }
                        } else {
                            wrong += 1
                            if event["early"] as? Bool == true { early += 1 }
                        }
                    case "done": final = line
                    default: return
                    }
                }
            } catch { return }
        }
        try await wait { self.inFront }
        activation = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self,
                    NSWorkspace.shared.frontmostApplication?.processIdentifier != self.child.processIdentifier
                else { return }
                self.windowID = nil
                self.server.live.stop()
            }
        }
        server.live.start(session: UUID(), epoch: 0, visual: false) { [weak self] _ in
            guard let self, let onContext else { return }
            onContext(context)
        }
        let data = try await server.discover()
        guard let tools = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            throw Failure.invalidCatalog
        }
        let allowed = tools.filter {
            ["desktop_snapshot", "desktop_find", "desktop_click"].contains($0["name"] as? String ?? "")
        }
        guard allowed.count == 3 else { throw Failure.invalidCatalog }
        catalog = try JSONSerialization.data(withJSONObject: allowed, options: .sortedKeys)
        try await wait { self.context != nil }
        try await send("start")
        guard let context else { throw Failure.lostWindow }
        return context
    }

    private func wait(_ condition: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard child.isRunning, ContinuousClock.now < end else { throw Failure.missingEvent }
            try await Task.sleep(for: .milliseconds(4))
        }
    }

    private func send(_ command: String) async throws {
        guard inFront, !done else { throw Failure.lostWindow }
        let before = shown
        try commands.fileHandleForWriting.write(contentsOf: Data((command + "\n").utf8))
        try await wait { command == "hold" ? self.held : self.shown > before }
    }

    func replace() async throws { try await send("replace") }
    func hold() async throws { try await send("hold") }
    func resetTurn() { server.resetTurn() }
    func prime() { if let context { server.primeAccessibility(for: context) } }

    func perform(_ action: SkydiveAction) async -> SkydiveOutcome {
        guard inFront, let windowID, action.frameID == nil, action.continuousID == nil,
            action.prefersWorkspace != true,
            var fields = try? JSONSerialization.jsonObject(with: action.arguments ?? Data("{}".utf8)) as? [String: Any]
        else { return .blocked("Fixture unavailable.") }
        var scoped = action
        switch action.target {
        case "desktop_snapshot", "desktop_find":
            guard fields["app"] == nil || fields["app"] as? String == "OpenHootReactionLab",
                fields["window_id"] == nil || fields["window_id"] as? String == windowID,
                fields["surface"] == nil, fields["root"] == nil, fields["force_electron_a11y"] == nil,
                action.target == "desktop_snapshot" || action.focusID == nil && action.planID == nil
            else { return .blocked("Only the fixture window is available.") }
            // Internal receipt and plan reads are already bound to this exact window by the desktop.
            if action.focusID == nil && action.planID == nil {
                fields["window_id"] = windowID
                fields["app"] = "OpenHootReactionLab"
                guard let args = try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys) else {
                    return .blocked("Invalid fixture request.")
                }
                scoped = SkydiveAction(target: action.target, arguments: args)
            }
        case "desktop_click":
            guard !held, !done, Set(fields.keys).isSubset(of: ["ref_id", "timeout_ms"]),
                let ref = fields["ref_id"] as? String, ref.hasPrefix("@")
            else { return .blocked("Only observed fixture references are available.") }
        default: return .blocked("Tool unavailable in fixture.")
        }
        let result = await SkydiveDesktop.perform(scoped, server: server) { self.inFront }
        guard inFront else {
            server.live.stop()
            return .blocked("Fixture lost focus.")
        }
        return result
    }

    func awaitHit(_ number: Int) async throws {
        try await wait { self.times.count >= number || self.wrong > 0 }
        if wrong != 0 { throw Failure.missedClick }
    }

    func awaitSummary() async throws { try await wait { self.done } }

    func close() {
        if let activation { NSWorkspace.shared.notificationCenter.removeObserver(activation) }
        activation = nil
        server.close()
        reader?.cancel()
        try? commands.fileHandleForWriting.close()
        if child.isRunning { child.waitUntilExit() }
    }
}
