import CoreGraphics
import Foundation
import OpenHootConnectorContracts
import Synchronization

/// Checked from the AX serial executor and the main actor. Starting and finishing a
/// correction between two checks must still invalidate work from the earlier instruction.
final class ComputerUseControl: Sendable {
    private struct State: Sendable {
        var epoch: UInt64 = 0
        var held = false
        var draft: Int?
        var launchRevision: Int?
        var previewEpoch: UInt64 = 1 << 63
        var sample: DesktopView?
        var staged: DesktopView?
    }
    private let state = Mutex(State())

    @discardableResult func hold(_ active: Bool, preparing: Int? = nil, launchRevision: Int? = nil) -> Bool {
        state.withLock {
            let draft = active ? preparing : nil
            let launch = active && draft == nil ? launchRevision : nil
            guard active != $0.held || draft != $0.draft || launch != $0.launchRevision else { return false }
            $0.launchRevision = launch
            // A draft ticket cannot become an ordinary input ticket when listening
            // ends. Updating a draft leaves the final sample's release ticket intact.
            $0.draft = draft
            $0.previewEpoch &+= 1
            if active != $0.held {
                if active { $0.sample = nil }
                $0.staged = nil
                $0.held = active
                $0.epoch &+= 1
            }
            return true
        }
    }

    func invalidate() {
        state.withLock {
            $0.sample = nil
            $0.staged = nil
            $0.draft = nil
            $0.launchRevision = nil
            $0.previewEpoch &+= 1
            $0.epoch &+= 1
        }
    }

    // Only the next release of the current voice hold can make its newest sample eligible.
    // The value cannot authorize an action while the user is talking.
    var sampleTicket: UInt64? { state.withLock { $0.held ? $0.epoch &+ 1 : nil } }

    func offer(_ view: DesktopView) -> Bool {
        state.withLock {
            guard $0.held, view.liveSample, $0.epoch &+ 1 == view.ticket,
                $0.sample.map({ $0.captured <= view.captured }) ?? true
            else { return false }
            $0.sample = view
            return true
        }
    }

    /// Describe the current sample without consuming it. Only the native
    /// executor can claim it, once, after checking the current input epoch.
    func releasedSample(_ id: String) -> DesktopView? {
        state.withLock {
            guard !$0.held, let sample = $0.sample, $0.epoch == sample.ticket, sample.id == id else { return nil }
            return sample
        }
    }

    func takeSample(_ id: String) -> DesktopView? {
        state.withLock {
            guard !$0.held, let sample = $0.sample, $0.epoch == sample.ticket, sample.id == id else { return nil }
            $0.sample = nil
            return sample
        }
    }

    /// During a live turn a new picture can be prepared while the model owns
    /// an earlier one. Only the executor can commit a new binding for a decision.
    func stage(_ view: DesktopView) -> Bool {
        state.withLock {
            guard !$0.held, view.liveSample, view.ticket == $0.epoch, view.window != 0,
                $0.staged.map({ $0.captured <= view.captured }) ?? true,
                $0.sample.map({ $0.captured <= view.captured }) ?? true
            else { return false }
            $0.staged = view
            return true
        }
    }

    func promote(_ id: String, image: Data) -> DesktopView? {
        state.withLock {
            guard !$0.held, let staged = $0.staged, staged.ticket == $0.epoch,
                staged.id == id, staged.matchesSample(image),
                staged.app.bundleID != "com.google.Chrome" || staged.browser?.tab.id == staged.window
            else { return nil }
            $0.staged = nil
            $0.sample = staged
            return staged
        }
    }

    func discardSample() {
        state.withLock {
            $0.sample = nil
            $0.staged = nil
        }
    }

    var held: Bool { state.withLock { $0.held } }

    func ticket(preview: Bool = false, draft: Int? = nil, launchRevision: Int? = nil) throws -> UInt64 {
        try state.withLock {
            // A confirmed request can activate one app during follow-up speech.
            // It never grants draft navigation, a command preview or ordinary input.
            if let launchRevision {
                guard launchRevision > 0, !preview, draft == nil, $0.held,
                    $0.draft == nil, $0.launchRevision == launchRevision
                else { throw ActInterruption.guidance }
                return $0.previewEpoch
            }
            if let draft {
                guard $0.held, $0.draft == draft else { throw ActInterruption.guidance }
                return $0.previewEpoch
            }
            if preview, $0.held, $0.draft != nil { return $0.previewEpoch }
            guard !$0.held else { throw ActInterruption.guidance }
            return $0.epoch
        }
    }

    func check(_ ticket: UInt64, preview: Bool = false, draft: Int? = nil, launchRevision: Int? = nil) throws {
        guard try self.ticket(preview: preview, draft: draft, launchRevision: launchRevision) == ticket
        else { throw ActInterruption.guidance }
    }
}

/// A snapshot for one act call. Read only hardware event counts, never keys, coordinates or
/// the combined session counts that also include OpenHoot's posted clicks and pointer moves.
struct ActInput: Equatable, Sendable {
    private let counts: [UInt32]
    private let pointerMotion: UInt32

    init(
        count: (CGEventSourceStateID, CGEventType) -> UInt32 = {
            CGEventSource.counterForEventType($0, eventType: $1)
        }
    ) {
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .scrollWheel,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        ]
        counts = types.map { count(.hidSystemState, $0) }
        pointerMotion = count(.hidSystemState, .mouseMoved)
    }

    func check(current: ActInput = ActInput(), requireStillPointer: Bool = true) throws {
        guard counts == current.counts, !requireStillPointer || pointerMotion == current.pointerMotion else {
            throw ActInterruption.takeover
        }
    }
}

enum ActInterruption: LocalizedError, Equatable, LocalInputInterruption {
    case takeover
    case guidance
    case valueSubmitted
    case changed(String)

    var userInput: Bool { self == .takeover || self == .valueSubmitted }

    var errorDescription: String? {
        switch self {
        case .guidance:
            "Voice input or task control changed. Wait for the new instruction and observe again before acting."
        case .takeover:
            "Input changed. Check the current window before acting."
        case .valueSubmitted:
            "Input changed after the next value was submitted. Check the result before acting."
        case .changed(let ref):
            "\(ref) changed while preparing the action. Call observe again before acting."
        }
    }

    func progress(done: [String], total: Int) -> String {
        let started = done.count + (self == .valueSubmitted ? 1 : 0)
        let skipped = total - started
        let status = "Stopped. \(done.count) of \(total) steps completed, \(skipped) skipped."
        return (done + [status, localizedDescription]).joined(separator: "\n")
    }
}

extension ElementTarget {
    /// A simulated click has a precise location. An AX operation highlights the control.
    func pointerFrame(for action: String) -> CGRect? {
        guard action == "press" || action == "select", let center,
            !actions.contains(where: { ["AXPress", "AXConfirm", "AXPick", "AXOpen"].contains($0) })
        else { return frame }
        return CGRect(x: center.x - 1, y: center.y - 1, width: 2, height: 2)
    }

    /// Bringing the app forward can focus the element. Its identity and meaning must stay the
    /// same, and a fallback click additionally needs the exact point that was checked.
    func validate(_ current: ElementTarget, clickAt point: CGPoint? = nil) throws {
        guard pid == current.pid, secure == current.secure, element.unfocused == current.element.unfocused,
            point == nil || current.center == point
        else { throw ActInterruption.changed(element.ref) }
    }
}

/// Use short checks for a focus change or an already verified write. A press may
/// navigate or open a slow dialog, so preserve the full verification window.
enum ActionPacing {
    static func after(_ action: String) -> Duration? {
        switch action {
        case "set_value": nil
        case "focus": .milliseconds(45)
        case "scroll_to": .milliseconds(90)
        default: .milliseconds(150)
        }
    }

    static func firstRead(quick: Bool) -> Duration { .milliseconds(quick ? 20 : 45) }
    static func nextRead(quick: Bool, index: Int) -> Duration {
        if index > 1 { return .milliseconds(150) }
        return .milliseconds(quick ? 35 : 65)
    }
}
