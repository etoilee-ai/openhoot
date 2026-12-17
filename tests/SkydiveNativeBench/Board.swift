import AppKit

/// A visible, opt-in fixture. A separate process drives the buttons via Accessibility.
/// Only the scorer knows the next position. The first event contains no answer.
@MainActor
final class ReactionBoard: NSObject, NSApplicationDelegate {
    private enum Scenario: String, CaseIterable {
        case delay, duplicate, focus, replacement
    }

    private let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 620, height: 254), styleMask: [.titled],
        backing: .buffered, defer: false)
    private let prompt = NSTextField(labelWithString: "Waiting for the first target")
    private let editor = NSTextField(frame: NSRect(x: 414, y: 214, width: 186, height: 24))
    private var buttons = [NSButton]()
    private var seed: UInt64
    private let rounds: Int
    private let dynamic: Bool
    private var index = -1
    private var errors = 0
    private var early = 0
    private var replacements = 0
    private var started: ContinuousClock.Instant?
    private var lastHit: ContinuousClock.Instant?
    private var samples = [Double]()

    init(rounds: Int, seed: UInt64, dynamic: Bool) {
        self.rounds = rounds
        self.seed = seed
        self.dynamic = dynamic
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
        if dynamic {
            prompt.frame.size.width = 380
            editor.placeholderString = "Temporary focus"
            editor.isHidden = true
            window.contentView?.addSubview(editor)
        }
        for i in 0..<20 { buttons.append(makeButton(i)) }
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

    private func makeButton(_ i: Int) -> NSButton {
        let button = NSButton(title: "Other", target: self, action: #selector(clicked))
        button.tag = i
        button.bezelStyle = .regularSquare
        button.frame = NSRect(x: 16 + i % 5 * 119, y: 155 - i / 5 * 47, width: 110, height: 40)
        window.contentView?.addSubview(button)
        return button
    }

    private func receive(_ command: String) {
        switch command {
        case "start" where index == -1:
            advance()
        case "hold" where !dynamic && started != nil:
            started = nil
            buttons[index].title = "Other"
            prompt.stringValue = "Waiting for a new target"
            emit("held")
        case "replace" where !dynamic && index >= 0 && samples.count < rounds:
            replacements += 1
            advance()
        case "quit": NSApp.terminate(nil)
        default: emit("invalid")
        }
    }

    private func advance() {
        let previous = index
        if index >= 0 { buttons[index].title = "Other" }
        repeat {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1
        } while Int((seed >> 32) % UInt64(buttons.count)) == index
        index = Int((seed >> 32) % UInt64(buttons.count))
        guard dynamic && previous >= 0 else {
            present()
            return
        }
        // Keep the same target order as the static run for a given seed.
        started = nil
        let scenario = Scenario.allCases[(samples.count - 1) % Scenario.allCases.count]
        prompt.stringValue = "Updating…"
        switch scenario {
        case .delay: break
        case .duplicate:
            buttons[index].title = "Target"
            buttons[previous].title = "Target"
        case .focus:
            editor.isHidden = false
            window.makeFirstResponder(editor)
        case .replacement:
            // Retire the old object, not just its title. Stale coordinates now hit a decoy.
            buttons[previous].removeFromSuperview()
            buttons[previous] = makeButton(previous)
            replacements += 1
        }
        window.displayIfNeeded()
        let delay = 220 + Int(seed % 181)
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delay)) {
            if scenario == .focus {
                self.window.makeFirstResponder(nil)
                self.editor.isHidden = true
            }
            self.buttons[previous].title = "Other"
            self.present()
        }
    }

    private func present() {
        buttons[index].title = "Target"
        prompt.stringValue = "Round \(samples.count + 1) of \(rounds)"
        window.displayIfNeeded()
        started = .now
        emit("shown", ["round": samples.count + 1, "replacements": replacements])
    }

    @objc private func clicked(_ sender: NSButton) {
        let now = ContinuousClock.now
        let elapsed = started.map { (now - $0) / .milliseconds(1) }
        let correct = elapsed != nil && sender === buttons[index]
        if !correct { errors += 1 }
        let premature = elapsed == nil && samples.count < rounds
        if premature { early += 1 }
        var hit: [String: Any] = [
            "round": samples.count + 1, "correct": correct, "ms": elapsed ?? -1, "early": premature,
        ]
        if let lastHit { hit["interval_ms"] = (now - lastHit) / .milliseconds(1) }
        emit("hit", hit)
        guard correct, let elapsed else { return }
        lastHit = now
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
                    "correct": samples.count, "wrong": errors, "early": early, "missed": rounds - samples.count,
                    "replacements": replacements,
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
        guard args.count == 5 || args.count == 6 && args[5] == "--dynamic",
            args[1] == "--rounds", let rounds = Int(args[2]),
            (1...1000).contains(rounds), args[3] == "--seed", let seed = UInt64(args[4])
        else { exit(2) }
        let app = NSApplication.shared
        app.setActivationPolicy(.regular)
        let board = ReactionBoard(rounds: rounds, seed: seed, dynamic: args.count == 6)
        app.delegate = board
        withExtendedLifetime(board) { app.run() }
    }
}
