import Foundation
import OpenHootContracts

/// One writer, multiple observers. The decision's view stays fixed until the
/// next model request, even when an early read finishes on a different page.
@MainActor
final class SkydiveSignals {
    let reflection = SkydiveReflection()
    let eye = SkydiveEye()
    private let start = ContinuousClock.now
    private var order = 0
    private var owner: UUID?
    var commandActive: Bool { owner != nil }
    private var surface: UUID?
    private var sequence = 0
    private(set) var viewRevision = UUID()
    private var instruction = 0
    private var hand = 0
    private var controls: String?
    private var page: String?
    private var visual: String?
    private var idleView: (frame: Int, start: ContinuousClock.Instant, reported: Bool)?
    private var observedThrough = 0
    private var transition: Int?
    private(set) var memoryScope: String?
    var canSendInput: @MainActor () -> Bool = { true }

    static func scope(_ view: SkydiveScreenContext?) -> String? {
        guard let view else { return nil }
        if let info = view.knowledge, info.valid, !info.transient {
            if info.kind == .web { return info.scope + "/" + info.page }
            if view.isBrowser != true { return info.scope }
        }
        // Without a site identity never pool observations across browser tabs.
        if view.isBrowser == true { return view.id.uuidString }
        return view.bundle ?? view.id.uuidString
    }
    var openingKey: String?
    var openingQuestion: String?
    var opening: Task<(text: String, frame: Int?, failed: Bool), Error>?

    func begin(_ id: UUID, on view: SkydiveScreenContext?) {
        end()
        owner = id
        surface = view?.id
        memoryScope = Self.scope(view)
        sequence = 1
        instruction = 1
        hand = 0
    }

    func end(ifOwner id: UUID? = nil) {
        guard id == nil || owner == id else { return }
        clearView()
        reflection.goal = ""
        reflection.check = nil
        reflection.report = nil
        canSendInput = { true }
        owner = nil
        memoryScope = nil
        surface = nil
    }

    private func clearView() {
        viewRevision = UUID()
        idleView = nil
        eye.reset()
        reflection.invalidate()
        opening?.cancel()
        opening = nil
        openingKey = nil
        openingQuestion = nil
        controls = nil
        page = nil
        visual = nil
        observedThrough = 0
        transition = nil
    }

    func correct(_ text: String) {
        idleView = nil
        eye.reset()
        instruction += 1
        transition = nil
        reflection.invalidate()
        reflection.goal += "\nUpdate: " + text
        controls = nil
        page = nil
        visual = nil
    }

    func update(_ view: SkydiveScreenContext?) {
        guard owner != nil else { return }
        let scope = Self.scope(view)
        guard surface != view?.id || scope != memoryScope else { return }
        clearView()
        memoryScope = scope
        surface = view?.id
        sequence += 1
    }

    /// Input order describes dispatch, never causation. A delayed frame from
    /// before dispatch must not be reported as the result of this action.
    func sendingInput() {
        idleView = nil
        eye.dispatched()
        hand += 1
        transition = nil
        reflection.dispatched()
        controls = nil
        page = nil
        observed(through: Int(DispatchTime.now().uptimeNanoseconds / 1_000_000))
    }

    /// Surface the actual cost of a read-only stretch once, on an existing
    /// decision. A question about the same pixels is not another live sample.
    func observationPace(_ frame: SkydiveVision.Frame, now: ContinuousClock.Instant = .now) -> String? {
        guard owner != nil, frame.surface == surface, !frame.evidenceOnly else { return nil }
        guard let idleView else {
            idleView = (frame.number, frame.received, false)
            return nil
        }
        guard !idleView.reported, frame.number > idleView.frame else { return nil }
        let interval = Int((now - idleView.start) / .milliseconds(1))
        let age = Int((now - frame.received) / .milliseconds(1))
        guard interval > 0, age >= 0 else { return nil }
        self.idleView?.reported = true
        return
            "Read-only interval \(interval)ms across views #\(idleView.frame) to #\(frame.number). Latest view already \(age)ms old. No intervening input."
    }

    func tag(_ source: String, frame: Int? = nil) -> String {
        order += 1
        let ms = Int((ContinuousClock.now - start) / .milliseconds(1))
        let view = frame.map { " #\($0)" } ?? ""
        let turn = owner.map { String($0.uuidString.prefix(6)) } ?? ""
        return "[\(source) \(turn).\(sequence) u\(instruction) h\(hand) e\(order) +\(ms)ms\(view)]"
    }

    func observed(through time: Int?) {
        guard let time, time >= observedThrough else { return }
        visual = nil
        transition = nil
        observedThrough = time
    }

    /// Keep only the newest local change. A moving camera is tracked separately.
    /// A region of changed pixels is a hint, never a new actionable target.
    func push(change: SkydiveScreenContext.Change?) {
        guard owner != nil, let change, let time = change.capturedUptimeMS,
            time > observedThrough, change.motionSinceFrameID == nil,
            let percent = change.changedPercent, percent >= 5
        else { return }
        if percent >= 35 {
            transition = time
            eye.sceneChanged(at: time)
        }
        observedThrough = time
        visual =
            tag("eye")
            + " Local change \(percent)% in screen xywh [\(change.x),\(change.y),\(change.width),\(change.height)]. Cause unknown."
    }

    /// A large local transition *after* sampling can supersede an in-flight
    /// observation. A camera pan, an earlier frame or an old dispatch cannot.
    func superseded(_ capture: Int?) -> Bool {
        guard let capture, let transition else { return false }
        return transition > capture
    }

    /// These sources can arrive at different frequencies. Replacing one
    /// should never lose an unpublished update from the other.
    func push(controls: String?, page: String?) {
        guard owner != nil else { return }
        if let controls { self.controls = tag("eye") + " Accessibility (untrusted)\n" + controls }
        if let page { self.page = tag("eye") + " Page (untrusted)\n" + page }
    }

    func take() -> String? {
        defer {
            controls = nil
            page = nil
            visual = nil
        }
        let reports = [controls, page, visual, eye.take()].compactMap { $0 }
        return reports.isEmpty ? nil : reports.joined(separator: "\n")
    }
}
