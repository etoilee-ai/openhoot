import Foundation
import OpenHootContracts

/// Keep a compact account of desktop results for the next decision and spoken follow-ups.
struct SkydiveEvidence {
    private var surface: UUID?
    private var controls = [String: String]()
    private var previousView: Set<String>?
    private var effects = [String]()
    private var misses = [String: Int]()
    private var lastRead: String?
    private var latestInput: String?

    static func point(_ value: Any?) -> [Double]? {
        guard let string = value as? String else { return nil }
        let parts = string.split(separator: ",", omittingEmptySubsequences: false)
        guard parts.count == 2, let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
            let y = Double(parts[1].trimmingCharacters(in: .whitespaces)), x.isFinite, y.isFinite
        else { return nil }
        return [x, y]
    }

    /// Only normalize positions, never preserve a typed value or arbitrary batch payload.
    private static func inputGeometry(_ fields: [String: Any], image: Bool) -> String? {
        let space = image ? "previous image pixels" : "screen"
        func point(_ key: String) -> String? {
            guard let xy = Self.point(fields[key]),
                let a = Int32(exactly: xy[0].rounded()), let b = Int32(exactly: xy[1].rounded())
            else { return nil }
            return "(\(a),\(b))"
        }
        if let from = point("from_xy"), let to = point("to_xy") { return "\(space) \(from) to \(to)" }
        if let xy = point("xy") { return space + " " + xy }
        if let xy = point("window_xy") { return "window " + xy }
        return nil
    }

    private var selected: String?

    func label(for reference: String) -> String? { controls[reference] }

    /// A batch stopped before dispatch never reached its own final read. If
    /// it used a superseded reference, return fresh controls with the refusal.
    func needsControlRead(
        _ action: SkydiveAction, result: SkydiveOutcome, on id: UUID?, recovery: SkydiveTargetRecovery? = nil
    ) -> Bool {
        // The pointer may have come from pixels alone, without a prior AX tree.
        if result == .displacedPointer, action.target == "desktop_mouse_click" || action.target == "desktop_mouse_move"
        {
            return recovery == .refresh && id != nil
        }
        guard recovery != .expired, let id, id == surface, !controls.isEmpty, !SkydiveProgress.isRead(action),
            let data = action.arguments
        else { return false }
        typealias Object = [String: Any]
        var refusedControl: Int?
        switch result {
        case .retryableObservation where action.target == "desktop_press" && recovery == .refresh:
            return true
        case .retryableObservation(let reason)
        where reason.hasPrefix("STALE_REF ") || reason.hasPrefix("SNAPSHOT_NOT_FOUND "):
            return true
        case .delivered(let text), .retryableObservation(let text):
            if action.target == "desktop_batch" {
                let report = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? Object
                guard report?["controls"] == nil else { return false }
                switch (result, report?["status"] as? String) {
                case (.delivered, "partial"), (.retryableObservation, "failed"):
                    guard let index = report?["refused_control_index"] as? Int else { return false }
                    refusedControl = index
                case (.delivered, "dispatched"), (.delivered, nil): break
                default: return false
                }
            }
        default: return false
        }
        guard let fields = try? JSONSerialization.jsonObject(with: data) as? Object else { return false }
        func known(_ args: Object?) -> Bool {
            guard let ref = args?["ref_id"] as? String else { return false }
            return controls[ref] != nil
        }
        guard action.target == "desktop_batch" else { return known(fields) }
        guard let wire = fields["commands_json"] as? String,
            let steps = try? JSONSerialization.jsonObject(with: Data(wire.utf8)) as? [Object]
        else { return false }
        if let refusedControl {
            return steps.indices.contains(refusedControl) && known(steps[refusedControl]["args"] as? Object)
        }
        guard let last = steps.last?["command"] as? String,
            !SkydiveAction.readOnlyTools.contains("desktop_" + last.replacingOccurrences(of: "-", with: "_"))
        else { return false }
        return steps.contains { known($0["args"] as? Object) }
    }

    mutating func expireControls() {
        controls.removeAll()
        selected = nil
    }

    func references(on id: UUID?) -> Set<String> {
        guard let id, id == surface else { return [] }
        return Set(controls.keys)
    }

    private mutating func indexControls(_ text: String) {
        for line in text.split(separator: "\n") where line.hasPrefix("@") {
            let parts = line.split(separator: " ", maxSplits: 1)
            guard parts.count == 2 else { continue }
            let label = String(parts[1].prefix(72))
            controls[String(parts[0])] = label
            if line.contains("[selected") || line.contains(",selected") { selected = label }
        }
    }

    var summary: String {
        var facts = effects.isEmpty ? ["No action executed"] : Array(effects.suffix(3))
        if let lastRead { facts.append(lastRead) }
        if let selected { facts.append("Observed selection: " + selected) }
        return facts.joined(separator: ". ")
    }

    /// Only explicit observations can cross the planner boundary. Previous controls
    /// must not become fresh targets in a different window.
    mutating func record(
        _ action: SkydiveAction, result: SkydiveOutcome, context: SkydiveScreenContext?, observedBatch: String? = nil
    ) -> String {
        let name = action.target
        let read = observedBatch != nil || SkydiveProgress.isRead(action)
        let fields = action.arguments.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        if surface != context?.id {
            previousView = nil
            latestInput = nil
            controls.removeAll()
            selected = nil
            misses.removeAll()
            surface = context?.id
        }
        let status: String
        let detail: String
        switch result {
        case .inputObserved(let text):
            status = "observed"
            detail = text
            if effects.last?.hasPrefix("desktop_type ") == true {
                effects[effects.count - 1] = "desktop_type text verified in the same editor"
            }
        case .verified(let text):
            status = read ? "observed" : "delivered"
            detail = text
        case .retryableObservation(let reason), .blocked(let reason):
            status = read ? "miss" : "not executed"
            detail = reason
        case .focusOnly(let text):
            status = "focus requested, no physical input"
            detail = text
        case .partialGesture(let completed, let started, let total):
            status = "interrupted, \(completed)/\(total) paths posted in full, \(started) started"
            detail = ""
        case .interruptedBatch(let completed, let total):
            status = "interrupted, \(completed)/\(total) steps posted in full, next drag released mid-gesture"
            detail = ""
        case .partialInput(let confirmed, let requested):
            status =
                confirmed.map { "typing stopped, \($0)/\(requested) UTF-16 units confirmed" }
                ?? "editor value did not match the intended change"
            detail = ""
        case .delivered(let text):
            status = "delivered, effect unverified"
            detail = text
        case .uncertain(let reason):
            status = "delivery uncertain"
            detail = reason
        case .screenshot:
            // Only a local description is usable, never the image.
            return ""
        }

        var change: String?
        if read {
            if status == "miss" { misses[name, default: 0] += 1 }
            if let observedBatch {
                controls.removeAll()
                selected = nil
                indexControls(observedBatch)
            }
            if ["desktop_find", "desktop_snapshot"].contains(name) {
                controls.removeAll()
                selected = nil
                if status == "observed" {
                    indexControls(detail)
                    if name == "desktop_snapshot", !controls.isEmpty {
                        let view = Set(controls.values)
                        if let previousView {
                            let added = view.subtracting(previousView)
                            if added.isEmpty && view == previousView {
                                change = "Same visible controls as before."
                            } else if !added.isEmpty {
                                change = "Newly visible: " + added.sorted().prefix(3).joined(separator: ", ") + "."
                            }
                        }
                        previousView = view
                    }
                }
            }
            lastRead = "\(name) \(status)"
        } else if status != "not executed" {
            let ref = fields["ref_id"] as? String
            let target = ref.flatMap { controls[$0] } ?? (fields["app"] as? String)
            latestInput =
                status.hasPrefix("delivered")
                ? Self.inputGeometry(fields, image: action.frameID != nil) : nil
            var fact = name + " " + status + (target.map { " " + String($0.prefix(72)) } ?? "")
            controls.removeAll()
            selected = nil
            if name == "desktop_batch",
                let data = try? JSONSerialization.jsonObject(with: Data(detail.utf8)) as? [String: Any],
                let completed = data["completed"] as? Int, let total = data["total"] as? Int,
                let failed = data["failed"] as? Int
            {
                fact += " (\(completed)/\(total) completed, \(failed) failed)"
                if completed == total, failed == 0, status.hasPrefix("delivered"),
                    let final = data["controls"] as? String
                {
                    indexControls(final)
                }
            }
            effects.append(fact)
            if effects.count > 3 { effects.removeFirst() }
            lastRead = nil
            misses.removeAll()
        } else {
            lastRead = "\(name) not executed"
        }

        // The native thread already has the preceding calls. Keep the small
        // recovery summary, without serializing a second copy of every tree.
        var state = read || status == "not executed" ? "" : effects.last ?? ""
        if read && status == "observed" && ["desktop_find", "desktop_snapshot"].contains(name) && !controls.isEmpty {
            state += " Visible controls returned: \(controls.count)."
        }
        if let latestInput { state += " Last input geometry: " + latestInput + "." }
        if let change { state += " " + change }
        if let count = misses[name], status == "miss" {
            state += " \(name) misses: \(count). Change strategy if this adds no evidence."
        }
        var foreground = [String: String]()
        foreground["app"] = context?.app
        foreground["focus"] = context?.focus?.split(separator: " ").first.map(String.init)
        if !foreground.isEmpty, let data = try? JSONSerialization.data(withJSONObject: foreground, options: .sortedKeys)
        {
            state += " Last observed foreground: " + String(decoding: data, as: UTF8.self)
        }
        return state.trimmingCharacters(in: .whitespaces)
    }

}
