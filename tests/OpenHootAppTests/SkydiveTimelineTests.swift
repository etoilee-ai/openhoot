import Foundation
import OpenHootContracts
import OpenHootInterface
import Testing

@testable import OpenHootPresentation

struct SkydiveTimelineTests {
    private typealias Row = SkydiveChatRecord.Row

    private func row(
        _ kind: String, _ text: String, _ start: Int?, _ end: Int?, command: UUID? = nil,
        accepted: Int? = nil, state: String = "completed", activity: String? = nil, taskFailed: Bool = false,
        receiptMS: Int? = nil, inputImages: Int? = nil, arguments: String? = nil
    ) -> Row {
        Row(
            id: UUID(), kind: kind, text: text, detail: nil, state: state, activity: activity,
            status: nil, diagnostic: nil, taskFailed: taskFailed, milliseconds: receiptMS,
            startOffsetMS: start, endOffsetMS: end, associatedOffsetMS: accepted, commandID: command,
            arguments: arguments, inputImages: inputImages)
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
        #expect(timeline.tracks[.eye]?.map(\.row) == [unused, used, finalRead])
        #expect(timeline.tracks[.hand]?.map(\.row) == [plan])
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
        #expect(
            selected.tracks[.eye]?.map(\.row.text) == ["desktop_find", "desktop_screenshot"] && selected.span == 470)
    }

    @Test func fourTracksSeparateReadsFromActionsEvenWhenTheTargetIsAControl() {
        let id = UUID()
        let timeline = SkydiveTimeline(
            record([
                row("user", "Open", 0, 20, command: id, accepted: 20),
                row("step", "desktop_list_windows", 21, 24, command: id),
                row("step", "desktop_get", 24, 27, command: id, arguments: #"{"ref_id":"@web1:e3"}"#),
                row("step", "web_search", 27, 29, command: id),
                row("decision", "Choice", 29, 32, command: id),
                row("step", "desktop_launch", 35, 54, command: id, activity: "action"),
                row("step", "Shell", 56, 57, command: id, activity: "unknown"),
                row("step", "desktop_click", 58, 60, command: id, arguments: #"{"window_control":"close"}"#),
                row("step", "desktop_click", 62, 64, command: id, arguments: #"{"ref_id":"@web1:e3"}"#),
                row("step", "desktop_click", 65, 69, command: id, arguments: #"{"ref_id":"@s1:e3"}"#),
                row("step", "desktop_mouse_click", 74, 82, command: id, arguments: #"{"frame_id":"aaaabbbbcccc"}"#),
                row("step", "desktop_press", 84, 86, command: id),
                row("step", "desktop_screenshot", 90, 96, command: id, arguments: #"{"output_path":"example.png"}"#),
                row("assistant", "Done", 96, 99, command: id),
            ]))
        #expect(SkydiveTimeline.Lane.allCases == [.ear, .eye, .brain, .hand])
        #expect(timeline.tracks.count == 4)
        let reads: [SkydiveTimeline.Source] = [.workspaceRead, .pageRead, .search]
        #expect(timeline.tracks[.eye]?.map(\.source) == reads)
        let operations: [SkydiveTimeline.Source] = [
            .appAction, .shell, .appAction, .pageInput, .accessibilityInput, .frameInput, .input, .export,
        ]
        #expect(timeline.tracks[.hand]?.map(\.source) == operations)
        let decisions: [SkydiveTimeline.Source] = [.decision, .reply]
        #expect(timeline.tracks[.brain]?.map(\.source) == decisions)
        #expect(timeline.firstActions == [15])
    }

    @MainActor @Test func previewOnlySnapshotsAndNumberedFramesAreVisualEvenWhenTheToolNameIsShared() {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        chat.commandID = UUID()
        let turn = SkydiveLiveTurn(chat: chat)
        turn.begin("desktop_snapshot")
        turn.completeAction(.verified("Controls"))
        turn.begin("desktop_snapshot")
        turn.completeAction(.verified("Workspace"), observerRead: true)
        chat.archiveFrame(number: 3, frameID: nil, stamp: "450ms", source: "desktop_snapshot")
        let timeline = SkydiveTimeline(record(chat.finishArchive()))
        let expected: [SkydiveTimeline.Source] = [.controlRead, .image, .image]
        #expect(timeline.tracks[.eye]?.map(\.source) == expected)
        #expect(timeline.visionCalls == 0)
    }

    @Test func measuredRequestsRetainControlDecisionsAndUnrelatedEstimates() {
        let id = UUID()
        let header = row("step", "sample", 0, 220, command: id)
        let measured = row("decision", "Model decision", 10, 120, command: id)
        let choice = row("step", "Choose next action", 125, 200, command: id, state: "observed")
        let other = row("step", "sample", 225, 280, command: UUID())
        let failed = row("step", "sample", 290, 340, command: id, state: "failed")
        let timeline = SkydiveTimeline(record([header, measured, choice, other, failed]))
        #expect(timeline.tracks[.brain]?.map(\.row) == [measured, choice, other, failed])
    }

    @MainActor @Test func publicChecksTraceToTheRightFrameAndDoNotReplaceTheGoalOrCountAsVision() throws {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        chat.commandID = UUID()
        chat.archiveStrategy("Check export options")
        chat.archiveFrame(number: 1, frameID: nil, stamp: "0 ms", source: "First capture")
        chat.archiveFrame(number: 2, frameID: nil, stamp: "1 ms", source: "Newer capture")
        chat.reflection(
            question: "Is export available?", answer: "Yes.", evidence: "The menu shows Export.", milliseconds: 0,
            frame: 1)
        chat.commandID = UUID()
        chat.archiveFrame(number: 1, frameID: nil, stamp: "2 ms", source: "Another command")
        let timeline = SkydiveTimeline(record(chat.finishArchive()))
        let check = try #require(timeline.events.first { $0.source == .reflection })
        #expect(check.lane == .brain)
        #expect(timeline.strategies.map(\.row.text) == ["Check export options", "Is export available?"])
        #expect(timeline.precedingStrategy(for: check) == "Check export options")
        #expect(timeline.evidenceFrame(for: check)?.status == "First capture")
        #expect(timeline.visionCalls == 0 && timeline.requestCount == 0 && timeline.attention.isEmpty)
    }

    @Test func visionCountsOnlyObserverReceiptsAndRetainsEarlierModelImageCounts() {
        let latest = UUID()
        let old = UUID()
        let saved = record([
            row("decision", "Model decision", 10, 50, command: old, inputImages: 2),
            row("decision", "Model decision", 56, 74, command: old, inputImages: 0),
            row("decision", "Model decision", 90, 100, command: latest, inputImages: 0),
            row("step", "desktop_screenshot", 112, 120, command: latest, state: "observed", activity: "observation"),
            row("step", "desktop_vision", 125, 140, command: latest, state: "observed", activity: "observation"),
            row("step", "desktop_vision", 145, 157, command: latest, state: "failed", activity: "observation"),
            row("parallel", "desktop_vision", 165, 170, command: latest, state: "observed"),
        ])
        let current = SkydiveTimeline(saved, command: latest)
        #expect(current.visionCalls == 2 && current.withImages == 0 && current.requestCount == 1)
        let previous = SkydiveTimeline(saved, command: old)
        #expect(previous.visionCalls == 0 && previous.withImages == 1 && previous.requestCount == 2)
    }

    @Test func missingOrInvalidOffsetsDoNotFabricateBarsOrResponseTimes() throws {
        let id = UUID()
        let legacy = row("step", "desktop_click", nil, nil, command: id, activity: "action", receiptMS: 85)
        let negative = row("user", "Open", -15, 10, command: id)
        let timeline = SkydiveTimeline(record([legacy, negative]))
        #expect(timeline.events.map(\.row) == [legacy, negative])
        #expect(timeline.tracks.isEmpty && timeline.span == nil)
        #expect(timeline.firstActions.isEmpty)

        let reversed = row("step", "desktop_find", 400, 300)
        let event = try #require(SkydiveTimeline(record([reversed])).events.first)
        #expect(event.start == 400 && event.end == nil && event.duration == nil)
    }
}
