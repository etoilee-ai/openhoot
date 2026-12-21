import Foundation
import OpenHootContracts
import OpenHootInterface

/// One clock for the whole selection. Tool receipts can have their own durations,
/// and both nested calls and the observer can overlap the main model.
package struct SkydiveTimeline {
    package typealias Row = SkydiveChatRecord.Row
    package enum Lane: CaseIterable, Sendable {
        case ear, eye, brain, hand
    }

    /// Classify the requested capability independently of delivery. A reference
    /// can locate an action target without making the action itself a read.
    package enum Source: Sendable {
        case speech, decision, reflection, reply
        case image, visualCheck, controlRead, pageRead, workspaceRead, search, background
        case input, pageInput, accessibilityInput, frameInput, batch, plan, continuous
        case appAction, controlAction, shell, export

        package var lane: Lane {
            switch self {
            case .speech: .ear
            case .decision, .reflection, .reply: .brain
            case .image, .visualCheck, .controlRead, .pageRead, .workspaceRead, .search, .background: .eye
            case .input, .pageInput, .accessibilityInput, .frameInput, .batch, .plan, .continuous,
                .appAction, .controlAction, .shell, .export:
                .hand
            }
        }

        init(_ row: Row) {
            switch row.kind {
            case "user": self = .speech
            case "parallel": self = .background
            case "reflection": self = .reflection
            case "strategy", "decision": self = .decision
            case "step":
                if row.activity == "frame" {
                    self = .image
                    return
                }
                let data = row.arguments.map { Data($0.utf8) }
                func fields() -> [String: Any]? {
                    data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                }
                switch SkydiveCapabilities.source(of: row.text, arguments: data) {
                case .eye:
                    switch row.text {
                    case "desktop_vision": self = .visualCheck
                    case "desktop_screenshot": self = .image
                    case "web_search": self = .search
                    case "desktop_snapshot", "desktop_find", "desktop_get", "desktop_is", "desktop_wait":
                        let ref = fields()?["ref_id"] as? String
                        self = ref?.hasPrefix("@web") == true ? .pageRead : .controlRead
                    default: self = .workspaceRead
                    }
                case .hand:
                    switch row.text {
                    case "desktop_control": self = .continuous
                    case "desktop_plan": self = .plan
                    case "desktop_batch": self = row.activity == "observation" ? .controlRead : .batch
                    case "desktop_screenshot", "desktop_clipboard_get": self = .export
                    case "Shell", "shell": self = .shell
                    case "desktop_launch", "desktop_close_app", "desktop_focus_window", "desktop_move_window",
                        "desktop_resize_window", "desktop_maximize", "desktop_minimize", "desktop_restore":
                        self = .appAction
                    case "desktop_click", "desktop_double_click", "desktop_triple_click", "desktop_right_click",
                        "desktop_hover", "desktop_drag", "desktop_mouse_click", "desktop_mouse_move",
                        "desktop_mouse_wheel",
                        "desktop_scroll", "desktop_scroll_to", "desktop_press", "desktop_type", SkydiveKeyHold.name:
                        let target = fields()
                        if target?["window_control"] != nil {
                            self = .appAction
                        } else if let ref = target?["ref_id"] as? String, ref.hasPrefix("@") {
                            self = ref.hasPrefix("@web") ? .pageInput : .accessibilityInput
                        } else {
                            self = target?["frame_id"] == nil ? .input : .frameInput
                        }
                    default: self = .controlAction
                    }
                case nil:
                    if SkydiveAction.isDesktopTool(row.text) || row.activity != nil {
                        self = row.activity == "observation" ? .workspaceRead : .controlAction
                    } else {
                        self = .decision
                    }
                }
            default: self = .reply
            }
        }
    }

    package struct Event: Identifiable, Sendable {
        package var id: UUID { row.id }
        package let row: Row
        package let source: Source
        package var lane: Lane { source.lane }
        package let start: Int?
        package let end: Int?
        package var duration: Int? {
            guard let start, let end else { return nil }
            return end - start
        }
        package var needsAttention: Bool {
            row.taskFailed || row.state == "cancelled" || row.state == "failed" || row.hasStepIssue
        }

        init(_ row: Row) {
            self.row = row
            source = Source(row)
            start = row.startOffsetMS.flatMap { $0 >= 0 ? $0 : nil }
            if let start, let finish = row.endOffsetMS, finish >= start {
                end = finish
            } else {
                end = nil
            }
        }
    }

    package struct Command: Identifiable {
        package let id: UUID
        package var title: String
    }

    /// Preserve all speech fragments matched to a command, including corrections.
    /// Unassigned observations remain available in the full session only.
    package static func commands(in record: SkydiveChatRecord) -> [Command] {
        var commands = [Command]()
        var indices = [UUID: Int]()
        for row in record.entries where row.kind == "user" {
            guard let id = row.commandID else { continue }
            if let index = indices[id] {
                commands[index].title += " " + row.text
            } else {
                indices[id] = commands.count
                commands.append(.init(id: id, title: row.text))
            }
        }
        return commands
    }

    package let events: [Event]
    package let tracks: [Lane: [Event]]
    package let origin: Int?
    package let span: Int?
    package let strategies: [Event]
    package let attention: [Event]
    package let requestCount: Int
    package let withImages: Int
    package let visionCalls: Int
    package let firstActions: [Int]

    package var firstActionMedian: Int? {
        guard !firstActions.isEmpty else { return nil }
        let low = firstActions[(firstActions.count - 1) / 2]
        let high = firstActions[firstActions.count / 2]
        return low + (high - low) / 2
    }

    /// Preserve event order for simultaneous signals. Never attach a later
    /// correction or a goal from another command to an earlier operation.
    package func precedingStrategy(for event: Event) -> String? {
        guard let id = event.row.commandID, event.start != nil, event.row.kind != "user" else { return nil }
        return events.prefix { $0.id != event.id }.last {
            $0.row.kind == "strategy" && $0.row.commandID == id
        }?.row.text
    }

    /// Frame numbers may be reused by a later command. Never infer a match
    /// from the nearest preview, as checks can finish out of order.
    package func evidenceFrame(for event: Event) -> Row? {
        guard event.source == .reflection || event.source == .visualCheck,
            let id = event.row.commandID, let title = event.row.status
        else { return nil }
        return events.last {
            $0.row.commandID == id && $0.row.activity == "frame" && $0.row.text == title
        }?.row
    }

    package init(_ record: SkydiveChatRecord, command: UUID? = nil) {
        let measured = Set(record.entries.filter { $0.kind == "decision" }.compactMap(\.commandID))
        let modelTitle = SkydiveCodexSelection(model: record.model).title
        let events = record.entries.compactMap { row -> Event? in
            guard row.kind != "learning", command == nil || row.commandID == command else { return nil }
            let event = Event(row)
            // Only the model header estimates the request duration. Choosing
            // a control, including a choice made during a key hold, is distinct.
            if row.kind == "step", event.source == .decision, row.state == "completed",
                row.text == modelTitle || row.text == record.model, row.commandID.map(measured.contains) == true,
                !event.needsAttention
            {
                return nil
            }
            return event
        }.sorted { ($0.start ?? .max) < ($1.start ?? .max) }
        self.events = events
        tracks = Dictionary(grouping: events.filter { $0.start != nil }, by: \.lane)
        origin = events.first?.start
        if let origin, let last = events.compactMap({ $0.end ?? $0.start }).max() {
            span = last - origin
        } else {
            span = nil
        }
        strategies = events.filter { $0.row.kind == "strategy" || $0.source == .reflection }
        attention = events.filter(\.needsAttention)
        // Only completed observer receipts describe an actual visual request.
        // Frame captures, predictions, and model tool proposals are separate.
        visionCalls =
            events.filter {
                $0.row.kind == "step" && $0.row.text == "desktop_vision" && $0.row.activity == "observation"
                    && ($0.row.state == "observed" || $0.row.state == "failed")
            }.count
        let requests = events.compactMap { $0.row.kind == "decision" ? $0.row.inputImages : nil }
        requestCount = requests.count
        withImages = requests.filter { $0 > 0 }.count

        // Measure only linked commands and action receipts. A blocked attempt,
        // an observation or an earlier prediction is not the first action.
        var accepted = [UUID: Int]()
        var actions = [UUID: Int]()
        for event in events {
            guard let id = event.row.commandID else { continue }
            if event.lane == .ear, let offset = event.row.associatedOffsetMS, offset >= 0 {
                accepted[id] = min(accepted[id] ?? offset, offset)
            }
            if event.lane == .hand, event.row.activity == "action",
                let start = event.start,
                actions[id] == nil
            {
                actions[id] = start
            }
        }
        firstActions = accepted.compactMap { id, offset in
            guard let start = actions[id], start >= offset else { return nil }
            return start - offset
        }.sorted()
    }
}

extension SkydiveChatRecord.Row {
    var hasStepIssue: Bool {
        guard kind == "step" else { return false }
        switch SkydiveLiveChat.Entry.State(rawValue: state) {
        case .failed, .notExecuted, .uncertain, .noResult: return true
        case .dispatched: return diagnostic != nil
        default: return false
        }
    }
}
