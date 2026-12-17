import AppKit
import OpenHootConnectorContracts
import OpenHootInterface

/// Draws the OpenHoot pointer: where Computer Use is about to act, in screen coordinates with the origin
/// at the top left of the main display, as Accessibility gives them (owner 2026-12-03).
@MainActor
package protocol ComputerUsePointing: AnyObject {
    /// Flies to `target` and returns once it is there.
    func approach(_ target: CGRect) async
    /// Voice actions render without waiting for an animation. A drag follows
    /// delivered samples, never the rest of a proposed path.
    func track(_ target: CGRect)
    func follow(_ point: CGPoint)
    var clickThroughWindow: CGWindowID? { get }
    /// A click at `point` ripples out from there.
    func click(at point: CGPoint)
    /// Dimmed while OpenHoot waits for the person to stop using the computer.
    func pause(_ paused: Bool)
    func draw(_ path: [CGPoint])
    /// Fades out; the next `approach` flies in again from the island.
    func leave()
    /// Taken off the screen while OpenHoot checks what lies under a point, so it never reads as
    /// covering it.
    func stepAside(_ aside: Bool)
}

extension ComputerUsePointing {
    package func draw(_ path: [CGPoint]) {}
}

/// What Computer Use is doing on this Mac where the person can see it (owner 2026-12-03): it tells
/// the island what it looks at or works in, draws the OpenHoot pointer over what it changes, and waits
/// while the person uses the keyboard or mouse before it acts in front. The app it worked in stays in
/// front afterwards, for the person to check the result (owner 2026-12-04).
@MainActor
package final class ComputerUsePresence {
    package enum Activity: Equatable, Sendable {
        /// Reading an app in the background.
        case looking(app: String)
        /// Changing something in an app.
        case acting(app: String)
        /// About to act in front, waiting for the person to stop using the computer.
        case waiting(app: String)
    }

    /// How long the island keeps telling what Computer Use did after its last call.
    package static let lineHold: Duration = .seconds(4)
    /// Keep even a one-frame key press visible. A slower action has no extra hold.
    private static let voiceActionMinimum: Duration = .milliseconds(120)
    /// How long the OpenHoot pointer stays where it last acted.
    package static let pointerHold: Duration = .seconds(3)
    /// How long the person must have left the keyboard and mouse alone before OpenHoot acts in front.
    package static let quiet: TimeInterval = 1.5
    /// How long an action in front waits for the person before it gives up.
    package static let patience: TimeInterval = 45

    package var onActivity: (@MainActor (Activity?) -> Void)?
    nonisolated let control = ComputerUseControl()
    let video = VoiceWindowVideo()

    package func voiceInput(_ active: Bool, preparing: Int? = nil, launchRevision: Int? = nil) {
        if active { video.reset() }
        guard control.hold(active, preparing: preparing, launchRevision: launchRevision) else { return }
        if active { pointer?.draw([]) }
        if case .waiting = activity { return }
        pointer?.pause(active && preparing == nil)
    }

    package func discardVoicePicture() {
        control.discardSample()
    }

    package func invalidateActions() {
        video.reset()
        control.invalidate()
        pointer?.draw([])
    }
    package var pointer: (any ComputerUsePointing)?
    package private(set) var activity: Activity? {
        didSet {
            if voiceSessionActive, case .acting = activity {
                voiceActionUntil = .now + Self.voiceActionMinimum
            } else {
                voiceActionUntil = nil
            }
            if activity != oldValue { onActivity?(activity) }
        }
    }

    private var voiceSessionActive = false
    private var voiceActionUntil: ContinuousClock.Instant?
    private var lineTimer: Task<Void, Never>?
    private var pointerTimer: Task<Void, Never>?
    private var pointerShown = false
    /// When OpenHoot last posted keys or clicks of its own, which are not the person's, and how long
    /// the person had been idle when it began.
    private var ownInput: (start: ContinuousClock.Instant, end: ContinuousClock.Instant, idleBefore: TimeInterval)?
    private var posting: (start: ContinuousClock.Instant, idleBefore: TimeInterval)?
    private var running = false
    private let idle: @MainActor (_ own: UserActivity.OwnInput?) -> TimeInterval

    package init(
        idle: @escaping @MainActor (_ own: UserActivity.OwnInput?) -> TimeInterval = {
            UserActivity.secondsIdle(own: $0)
        }
    ) {
        self.idle = idle
    }

    // MARK: Calls from Computer Use

    /// A voice session owns the island through mute and resume. Never carry a
    /// previously held caption or a delayed icon change across that boundary.
    package func setVoiceSessionActive(_ active: Bool) {
        guard active != voiceSessionActive else { return }
        voiceSessionActive = active
        pointerTimer?.cancel()
        pointerLeaves()
        lineTimer?.cancel()
        lineTimer = nil
        activity = nil
    }

    /// Delay only the visual transition, never the tool or the next observation.
    /// A new action cancels this transition before its own icon is shown.
    private func leaveVoiceAction(for next: Activity?) {
        guard let deadline = voiceActionUntil, deadline > .now else {
            activity = next
            return
        }
        lineTimer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.activity = next
        }
    }

    /// A tool reads an app.
    package func look(in app: String) {
        lineTimer?.cancel()
        if voiceSessionActive { return leaveVoiceAction(for: .looking(app: app)) }
        // Reading between two actions in the same app keeps telling of the work.
        if case .acting(app) = activity { return }
        activity = .looking(app: app)
    }

    /// A tool changes something in an app.
    package func act(in app: String) {
        lineTimer?.cancel()
        activity = .acting(app: app)
    }

    /// The OpenHoot pointer flies to what is about to change, unless the target is not on screen.
    package func approach(_ target: CGRect?) async {
        guard let target, !target.isEmpty, let pointer else { return }
        pointerTimer?.cancel()
        pointerShown = true
        if voiceSessionActive { pointer.track(target) } else { await pointer.approach(target) }
    }

    /// Only this particular click-through panel may be visible while dragging.
    var voicePointerWindow: CGWindowID? {
        guard voiceSessionActive, pointerShown else { return nil }
        return pointer?.clickThroughWindow
    }

    func followStroke(_ point: CGPoint) {
        guard voicePointerWindow != nil else { return }
        pointer?.follow(point)
    }

    /// A native press already accounts for input on its own.
    func indicateVoiceClick(at point: CGPoint) {
        if voiceSessionActive, pointerShown { pointer?.click(at: point) }
    }

    /// Annotation ink lives on the overlay, with no mouse button or change to the document.
    func mark(_ path: [CGPoint]) { pointer?.draw(path) }

    /// OpenHoot just clicked at `point`, after `postingInput`.
    package func click(at point: CGPoint) {
        pointer?.click(at: point)
        postedInput()
    }

    /// OpenHoot is about to post keys or a click: the person's use until now stays theirs.
    package func postingInput() { posting = (.now, personIdle) }

    /// OpenHoot just posted keys or a click: input since `postingInput` and until a moment later is its
    /// own.
    package func postedInput() {
        ownInput = (posting?.start ?? .now, .now, posting?.idleBefore ?? .infinity)
        posting = nil
    }

    /// Takes the pointer off the screen, or puts it back, while Computer Use checks what lies under
    /// a point. Whether it was on screen.
    @discardableResult package func pointerAside(_ aside: Bool) -> Bool {
        guard pointerShown, let pointer else { return false }
        pointer.stepAside(aside)
        return true
    }

    /// A tool call ended: the island keeps its line and the pointer stays a moment longer.
    package func settled() {
        lineTimer?.cancel()
        if voiceSessionActive {
            leaveVoiceAction(for: nil)
        } else {
            lineTimer = Task { [weak self] in
                try? await Task.sleep(for: Self.lineHold)
                guard !Task.isCancelled else { return }
                self?.activity = nil
            }
        }
        guard pointerShown else { return }
        pointerTimer?.cancel()
        pointerTimer = Task { [weak self] in
            try? await Task.sleep(for: Self.pointerHold)
            guard !Task.isCancelled else { return }
            self?.pointerLeaves()
        }
    }

    /// Seconds since the person last used the keyboard or mouse.
    package var personIdle: TimeInterval {
        idle(
            ownInput.map {
                UserActivity.OwnInput(
                    start: Self.seconds($0.start.duration(to: .now)),
                    end: Self.seconds($0.end.duration(to: .now)), idleBefore: $0.idleBefore)
            })
    }

    /// Returns once the person has left the keyboard and mouse alone for `quiet` seconds, so OpenHoot's
    /// keys and clicks in front never mix with theirs. A voice turn can wait until
    /// idle because it has its own cancellation and connection checks.
    package func waitForPerson(in app: String, untilIdle: Bool = false, check: LocalAccessCheck) async throws {
        let start = ContinuousClock.now
        var waited = false
        defer {
            if waited {
                if case .waiting = activity { activity = untilIdle ? nil : .acting(app: app) }
                if !control.held { pointer?.pause(false) }
            }
        }
        while true {
            let remaining = Self.quiet - personIdle
            guard remaining > 0 else { break }
            lineTimer?.cancel()
            if !waited {
                waited = true
                activity = .waiting(app: app)
                pointer?.pause(true)
            }
            try check()
            if !untilIdle && Self.seconds(start.duration(to: .now)) >= Self.patience {
                throw LocalToolError(
                    "The person kept using the keyboard or mouse for \(Int(Self.patience)) seconds, "
                        + "so nothing was done in front of them. Try again later, or do it without "
                        + "bringing \(app) forward.")
            }
            // Keep the full quiet period. Wake near its end and notice a correction promptly.
            try await Task.sleep(for: .seconds(min(0.1, max(0.01, remaining))))
        }
    }

    // MARK: Tasks

    /// Whether any task is running. When none is, the island stops telling of Computer Use and the
    /// pointer leaves.
    package func tasksRunning(_ running: Bool) {
        guard running != self.running else { return }
        self.running = running
        guard !running else { return }
        lineTimer?.cancel()
        if voiceSessionActive { leaveVoiceAction(for: nil) } else { activity = nil }
        pointerTimer?.cancel()
        pointerLeaves()
    }

    private func pointerLeaves() {
        guard pointerShown else { return }
        pointerShown = false
        pointer?.leave()
    }

    private static func seconds(_ duration: Duration) -> TimeInterval {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }
}
