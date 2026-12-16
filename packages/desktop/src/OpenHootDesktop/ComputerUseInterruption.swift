import CoreGraphics
import Foundation
import Synchronization

/// Checked from the AX serial executor and the main actor. Starting and finishing a
/// correction between two checks must still invalidate work from the earlier instruction.
final class ComputerUseControl: Sendable {
    private struct State: Sendable {
        var epoch: UInt64 = 0
        var held = false
        var draft: Int?
        var previewEpoch: UInt64 = 1 << 63
        var sample: DesktopView?
    }
    private let state = Mutex(State())

    @discardableResult func hold(_ active: Bool, preparing: Int? = nil) -> Bool {
        state.withLock {
            let draft = active ? preparing : nil
            guard active != $0.held || draft != $0.draft else { return false }
            // A draft ticket cannot become an ordinary input ticket when listening
            // ends. Updating a draft leaves the final sample's release ticket intact.
            $0.draft = draft
            $0.previewEpoch &+= 1
            if active != $0.held {
                if active { $0.sample = nil }
                $0.held = active
                $0.epoch &+= 1
            }
            return true
        }
    }

    func invalidate() {
        state.withLock {
            $0.sample = nil
            $0.draft = nil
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

    func takeSample(_ id: String) -> DesktopView? {
        state.withLock {
            guard !$0.held, let sample = $0.sample, $0.epoch == sample.ticket, sample.id == id else { return nil }
            $0.sample = nil
            return sample
        }
    }

    func discardSample() { state.withLock { $0.sample = nil } }

    var held: Bool { state.withLock { $0.held } }

    func ticket(preview: Bool = false, draft: Int? = nil) throws -> UInt64 {
        try state.withLock {
            if let draft {
                guard $0.held, $0.draft == draft else { throw ActInterruption.guidance }
                return $0.previewEpoch
            }
            if preview, $0.held, $0.draft != nil { return $0.previewEpoch }
            guard !$0.held else { throw ActInterruption.guidance }
            return $0.epoch
        }
    }

    func check(_ ticket: UInt64, preview: Bool = false, draft: Int? = nil) throws {
        guard try self.ticket(preview: preview, draft: draft) == ticket else { throw ActInterruption.guidance }
    }
}

/// A snapshot for one act call. Read only hardware event counts, never keys, coordinates or
/// the combined session counts that also include OpenHoot's posted clicks and pointer moves.
struct ActInput: Equatable, Sendable {
    private let counts: [UInt32]

    init(
        count: (CGEventSourceStateID, CGEventType) -> UInt32 = {
            CGEventSource.counterForEventType($0, eventType: $1)
        }
    ) {
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .scrollWheel, .mouseMoved,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        ]
        counts = types.map { count(.hidSystemState, $0) }
    }

    func check(current: ActInput = ActInput()) throws {
        guard self == current else { throw ActInterruption.takeover }
    }
}

enum ActInterruption: LocalizedError, Equatable {
    case takeover
    case guidance
    case valueSubmitted
    case changed(String)

    var errorDescription: String? {
        switch self {
        case .guidance:
            "Voice input or task control changed. Wait for the new instruction and observe again before acting."
        case .takeover:
            "The person took over. Wait for their instructions before acting again."
        case .valueSubmitted:
            "The person took over after the next value was submitted. It may have changed. Wait for their instructions."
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
