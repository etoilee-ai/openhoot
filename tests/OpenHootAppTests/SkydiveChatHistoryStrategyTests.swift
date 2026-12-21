import Foundation
import OpenHootInterface
import Testing

@testable import OpenHootPresentation

@MainActor
struct SkydiveChatHistoryStrategyTests {
    @Test func milestonesAndStrategyChecksStayInCommandOrderAcrossChatAndHistory() throws {
        let state = SkydivePresentation()
        let chat = state.chat
        chat.startArchive()
        state.phase = .understanding
        let first = UUID()
        chat.commandID = first
        state.transcribed("Export the document")
        state.associateSpeech("Export the document")
        let waiting = "[waiting] Check the next condition"
        state.showProgress(waiting)
        state.showInference("Model")
        state.showProgress(waiting)
        state.showProgress("[ready] Condition met. Running the next action.")
        #expect(state.stage == L10n.text("条件已满足，正在执行下一步。", "Condition met. Running the next action."))
        #expect(state.chatCaption == nil)
        state.showProgress("[progress] Conditional actions dispatched. Checking the result.")
        state.showProgress("[reassess] Same obstacle. Change the approach.")
        state.showProgress("[reassess] /Users/sample/private")
        chat.reflection(
            question: "[challenge] Is another path available?", answer: "The menu is enabled.",
            evidence: "Two actions are visible.", milliseconds: 30, frame: 9)
        let check = try #require(chat.entries.last)
        #expect(check.text == "Is another path available?" && check.outputSummary == "Two actions are visible.")
        #expect(chat.entries.allSatisfy { $0.commandID == first && !$0.text.hasPrefix("[") })
        state.showProgress("[reassess] Same obstacle. Change the approach.")
        state.transcribed("Use the menu")
        let second = UUID()
        chat.commandID = second
        state.associateSpeech("Use the menu")
        state.showProgress("[reassess] Same obstacle. Change the approach.")
        state.showProgress("Open menu")
        #expect(state.chatCaption == "Open menu")
        state.phase = .listening
        state.showProgress(waiting)
        let record = SkydiveChatRecord(
            id: UUID(), startedAt: .now, endedAt: .now, model: "Model", effort: "low", fast: false,
            entries: chat.finishArchive())
        let restored = state.history.entries(for: record)
        #expect(restored.map(\.id) == chat.entries.map(\.id))
        #expect(restored.map(\.activity) == [nil, .waiting, .ready, .progress, .reassess, .challenge, nil, .reassess])
        #expect(restored.last?.commandID == second)
        #expect(record.entries.last?.text == "Open menu")
        #expect(record.entries.allSatisfy { !$0.text.contains("/Users/") })
    }

    @Test func publicStagesAreSearchableTimelineEventsOnly() async throws {
        let state = SkydivePresentation()
        let chat = state.chat
        chat.startArchive()
        state.phase = .understanding
        let command = UUID()
        chat.commandID = command
        state.transcribed("Inspect the document")
        state.associateSpeech("Inspect the document")
        state.showInference("Model")
        state.thinking("Transient summary")
        state.showProgress("Inspect the document.")
        state.showProgress("Preview result")
        state.showProgress("Compare   headings")
        let step = chat.begin("desktop_find")
        chat.end(step, status: "Found")
        state.showProgress("Compare headings")
        let long = String(repeating: "字", count: 160)
        state.showProgress(long)
        state.showProgress("Compare headings")
        let next = UUID()
        chat.commandID = next
        state.showProgress("Compare headings")
        state.phase = .listening
        state.showProgress("Late update")
        #expect(chat.entries.map(\.text) == ["Inspect the document", "desktop_find"])

        let rows = chat.finishArchive()
        #expect(rows.map(\.kind) == ["user", "strategy", "step", "strategy", "strategy", "strategy"])
        let stages = rows.filter { $0.kind == "strategy" }
        #expect(
            stages.map(\.text) == [
                "Compare headings", String(long.prefix(120)), "Compare headings", "Compare headings",
            ])
        #expect(stages.map(\.commandID) == [command, command, command, next])
        for event in stages {
            #expect(event.state == "observed" && event.startOffsetMS != nil && event.endOffsetMS == event.startOffsetMS)
            #expect(event.arguments == nil && event.outputSummary == nil && event.diagnostic == nil)
        }
        let record = SkydiveChatRecord(
            id: UUID(), startedAt: .now, endedAt: .now, model: "Model", effort: "low", fast: false, entries: rows)
        let history = state.history
        history.connect(save: { _ in Issue.record("Unexpected save") }, load: { ([record], 0) }, delete: { _ in })
        history.refresh()
        try await eventually("history to finish loading") { !history.loading }
        #expect(history.matching("headings") == [record])
        #expect(history.matching("Transient summary").isEmpty)
        #expect(history.entries(for: record).map(\.id) == chat.entries.map(\.id))
    }

    @Test func disablingSavingDiscardsStagesWithoutClearingLiveChat() {
        let state = SkydivePresentation()
        state.history.connect(save: { _ in Issue.record("Unexpected save") }, load: { ([], 0) }, delete: { _ in })
        state.beginSession(UUID())
        state.phase = .understanding
        state.chat.commandID = UUID()
        state.transcribed("Check")
        state.showInference("Model")
        state.showProgress("Find the title")
        state.history.setSavingEnabled(false)
        state.showProgress("Read the introduction")
        state.history.setSavingEnabled(true)
        state.showProgress("Compare versions")
        #expect(state.chat.finishArchive().isEmpty)
        #expect(state.chat.entries.map(\.text) == ["Check"])
    }
}
