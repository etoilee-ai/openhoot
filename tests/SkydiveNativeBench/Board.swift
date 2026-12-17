import AppKit

/// A visible, opt-in fixture. A separate process drives the buttons via Accessibility.
/// Only the scorer knows the next position. The first event contains no answer.
@MainActor
final class ReactionBoard: NSObject, NSApplicationDelegate {
    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 620, height: 254), styleMask: [.titled],
        backing: .buffered, defer: false)
    private let prompt = NSTextField(labelWithString: "Waiting for the first target")
    private var buttons = [NSButton]()
    private var seed: UInt64
    private let rounds: Int
    private var index = -1
    private var errors = 0
    private var replacements = 0
    private var started: ContinuousClock.Instant?
    private var samples = [Double]()

    init(rounds: Int, seed: UInt64) {
        self.rounds = rounds
        self.seed = seed
    }

    private func emit(_ event: String, _ info: [String: Any] = [:]) {
        var message = info
        message["event"] = event
        do {
            let data = try JSONSerialization.data(withJSONObject: message, options: .sortedKeys)
            try FileHandle.standardOutput.write(contentsOf: data + Data([10]))
        } catch {
            NSApp.terminate(nil)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        window.title = "OpenHoot Reaction Lab"
        prompt.frame = NSRect(x: 18, y: 210, width: 580, height: 26)
        prompt.font = .systemFont(ofSize: 16, weight: .medium)
        window.contentView?.addSubview(prompt)
        for i in 0..<20 {
            let button = NSButton(title: "Other", target: self, action: #selector(clicked))
            button.tag = i
            button.bezelStyle = .regularSquare
            button.frame = NSRect(x: 16 + i % 5 * 119, y: 155 - i / 5 * 47, width: 110, height: 40)
            window.contentView?.addSubview(button)
            buttons.append(button)
        }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        DispatchQueue.main.async {
            self.emit(
                "ready",
                [
                    "pid": ProcessInfo.processInfo.processIdentifier,
                    "app": ProcessInfo.processInfo.processName, "window_id": "w-\(self.window.windowNumber)",
                ])
        }
        DispatchQueue.global(qos: .userInitiated).async {
            while let command = readLine() {
                DispatchQueue.main.async { self.receive(command) }
            }
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    private func receive(_ command: String) {
        switch command {
        case "start" where index == -1:
            advance()
        case "hold" where started != nil:
            started = nil
            buttons[index].title = "Other"
            prompt.stringValue = "Waiting for a new target"
            emit("held")
        case "replace" where index >= 0 && samples.count < rounds:
            replacements += 1
            advance()
        case "quit": NSApp.terminate(nil)
        default: emit("invalid")
        }
    }

    private func advance() {
        if index >= 0 { buttons[index].title = "Other" }
        repeat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
        } while Int((seed >> 32) % UInt64(buttons.count)) == index
        index = Int((seed >> 32) % UInt64(buttons.count))
        started = .now
        buttons[index].title = "Target"
        prompt.stringValue = "Round \(samples.count + 1) of \(rounds)"
        window.displayIfNeeded()
        emit("shown", ["round": samples.count + 1, "replacements": replacements])
    }

    @objc private func clicked(_ sender: NSButton) {
        let now = ContinuousClock.now
        let elapsed = started.map { (now - $0) / .milliseconds(1) }
        let correct = sender.tag == index && elapsed != nil
        if !correct { errors += 1 }
        emit("hit", ["round": samples.count + 1, "correct": correct, "ms": elapsed ?? -1])
        guard correct, let elapsed else { return }
        samples.append(elapsed)
        if samples.count < rounds {
            advance()
        } else {
            started = nil
            buttons[index].title = "Other"
            prompt.stringValue = "Finished"
            let times = samples.sorted()
            emit(
                "done",
                [
                    "correct": samples.count, "wrong": errors, "replacements": replacements,
                    "mean_ms": times.reduce(0, +) / Double(rounds),
                    "median_ms": (times[rounds / 2] + times[(rounds - 1) / 2]) / 2,
                    "p95_ms": times[(rounds * 95 - 1) / 100],
                ])
        }
    }
}

@main
enum ReactionLab {
    @MainActor static func main() {
        let args = CommandLine.arguments
        guard args.count == 5, args[1] == "--rounds", let rounds = Int(args[2]),
            (1...1000).contains(rounds), args[3] == "--seed", let seed = UInt64(args[4])
        else { exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let board = ReactionBoard(rounds: rounds, seed: seed)
        app.delegate = board
        withExtendedLifetime(board) { app.run() }
    }
}
