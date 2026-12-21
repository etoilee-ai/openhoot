import Foundation
import OpenHootContracts
import OpenHootInterface

/// One clock for the whole selection. Tool receipts can have their own durations,
/// and both nested calls and the observer can overlap the main model.
package struct SkydiveTimeline {
    package typealias Row = SkydiveChatRecord.Row
    package enum Lane: CaseIterable, Sendable {
        case speech, decision, observation, tool, parallel, reply

        init(_ row: Row) {
            switch row.kind {
            case "user": self = .speech
            case "parallel": self = .parallel
            case "strategy": self = .decision
            case "step":
                if row.activity == "observation" || SkydiveAction.readOnlyTools.contains(row.text)
                    || row.text == "desktop_screenshot" || row.text == "desktop_context"
                {
                    self = .observation
                } else if row.activity != nil || SkydiveAction.isDesktopTool(row.text)
                    || SkydiveCodexActivity.Tool(rawValue: row.text) != nil
                {
                    self = .tool
                } else {
                    self = .decision
                }
            default: self = .reply
            }
        }
    }

    package struct Event: Identifiable, Sendable {
        package var id: UUID { row.id }
        package let row: Row
        package let lane: Lane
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
            lane = Lane(row)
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
    package let parallelUsed: Int
    package let parallelTotal: Int
    package let firstActions: [Int]
    package let longest: Event?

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

    package init(_ record: SkydiveChatRecord, command: UUID? = nil) {
        let events = record.entries.compactMap { row in
            command == nil || row.commandID == command ? Event(row) : nil
        }.sorted { ($0.start ?? .max) < ($1.start ?? .max) }
        self.events = events
        tracks = Dictionary(grouping: events.filter { $0.start != nil }, by: \.lane)
        origin = events.first?.start
        if let origin, let last = events.compactMap({ $0.end ?? $0.start }).max() {
            span = last - origin
        } else {
            span = nil
        }
        strategies = events.filter { $0.row.kind == "strategy" }
        attention = events.filter(\.needsAttention)
        let parallel = events.filter { $0.lane == .parallel }
        parallelTotal = parallel.count
        parallelUsed = parallel.filter { $0.row.state == "observed" }.count
        longest = events.filter {
            ($0.row.kind == "step" || $0.row.kind == "parallel") && ($0.duration ?? 0) > 0
        }.max { ($0.duration ?? 0) < ($1.duration ?? 0) }

        // Measure only linked commands and action receipts. A blocked attempt,
        // an observation or an earlier prediction is not the first action.
        var accepted = [UUID: Int]()
        var actions = [UUID: Int]()
        for event in events {
            guard let id = event.row.commandID else { continue }
            if event.lane == .speech, let offset = event.row.associatedOffsetMS, offset >= 0 {
                accepted[id] = min(accepted[id] ?? offset, offset)
            }
            if event.lane == .tool, event.row.activity == "action", let start = event.start,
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
