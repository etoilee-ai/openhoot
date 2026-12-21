import Foundation
import OpenHootInterface
import OpenHootPresentation
import Testing

struct SkydiveTimelineTests {
    private typealias Row = SkydiveChatRecord.Row

    private func row(
        _ kind: String, _ text: String, _ start: Int?, _ end: Int?, command: UUID? = nil,
        accepted: Int? = nil, state: String = "completed", activity: String? = nil, taskFailed: Bool = false,
        receiptMS: Int? = nil
    ) -> Row {
        Row(
            id: UUID(), kind: kind, text: text, detail: nil, state: state, activity: activity,
            status: nil, diagnostic: nil, taskFailed: taskFailed, milliseconds: receiptMS,
            startOffsetMS: start, endOffsetMS: end, associatedOffsetMS: accepted, commandID: command)
    }

    private func record(_ rows: [Row]) -> SkydiveChatRecord {
        SkydiveChatRecord(
            id: UUID(), startedAt: .now, endedAt: .now, model: "sample", effort: "none", fast: true, entries: rows)
    }

    @Test func overlappingWorkUsesOneClockAndKeepsOutcomeSeparateFromReceipts() {
        let speech = row("user", "Inspect", 50, 300)
        let plan = row("step", "desktop_plan", 300, 950)
        let used = row("parallel", "Review", 320, 620, state: "observed")
        let unused = row("parallel", "Predict", 120, 230, state: "noResult")
        let finalRead = row("step", "desktop_snapshot", 680, 860, state: "observed", taskFailed: true)
        let timeline = SkydiveTimeline(record([unused, speech, plan, used, finalRead]))

        #expect(timeline.events.map(\.row) == [speech, unused, plan, used, finalRead])
        #expect(timeline.origin == 50)
        #expect(timeline.span == 900)
        #expect(timeline.longest?.row == plan)
        #expect(timeline.tracks[.observation]?.first?.row == finalRead)
        #expect(timeline.parallelUsed == 1 && timeline.parallelTotal == 2)
        #expect(timeline.attention.map(\.row) == [finalRead])
    }

    @Test func commandSelectionMeasuresFromFirstAssociationToFirstActionOfThatCommand() throws {
        let a = UUID()
        let b = UUID()
        let strategy = row("strategy", "Check available options", 380, 380, command: a, state: "observed")
        let saved = record([
            row("parallel", "Prefetch", 10, 70, state: "observed"),
            row("user", "Open", 50, 180, command: a, accepted: 200),
            row("step", "desktop_click", 205, 220, command: a, state: "notExecuted"),
            row("step", "desktop_find", 225, 275, command: a, state: "observed", activity: "observation"),
            row("step", "desktop_screenshot", 250, 255, command: a, activity: "action"),
            row("user", "the second one", 260, 350, command: a, accepted: 370),
            strategy,
            row("step", "desktop_click", 400, 520, command: a, state: "dispatched", activity: "action"),
            row("user", "Close", 430, 540, command: b, accepted: 550),
            row("step", "desktop_press", 590, 610, command: b, activity: "action"),
            row("step", "desktop_click", 620, 710, command: b, activity: "action"),
        ])

        #expect(SkydiveTimeline.commands(in: saved).map(\.title) == ["Open the second one", "Close"])
        #expect(SkydiveTimeline(saved).firstActionMedian == 120)
        let selected = SkydiveTimeline(saved, command: a)
        #expect(selected.firstActions == [200])
        #expect(selected.strategies.map(\.row) == [strategy])
        #expect(selected.attention.map(\.row.state) == ["notExecuted"])
        let action = try #require(selected.events.last)
        #expect(selected.precedingStrategy(for: action) == strategy.text)
        #expect(selected.precedingStrategy(for: selected.strategies[0]) == nil)
        #expect(selected.parallelTotal == 0 && selected.span == 470)
    }

    @Test func missingOrInvalidOffsetsDoNotFabricateBarsOrResponseTimes() throws {
        let id = UUID()
        let legacy = row("step", "desktop_click", nil, nil, command: id, activity: "action", receiptMS: 85)
        let negative = row("user", "Open", -15, 10, command: id)
        let timeline = SkydiveTimeline(record([legacy, negative]))
        #expect(timeline.events.map(\.row) == [legacy, negative])
        #expect(timeline.tracks.isEmpty && timeline.span == nil && timeline.longest == nil)
        #expect(timeline.firstActions.isEmpty)

        let reversed = row("step", "desktop_find", 400, 300)
        let event = try #require(SkydiveTimeline(record([reversed])).events.first)
        #expect(event.start == 400 && event.end == nil && event.duration == nil)
    }
}
