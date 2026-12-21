import Foundation
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import Testing

@testable import OpenHootPresentation

@MainActor
struct SkydiveChatHistoryTests {
    @Test func nativeReceiptsPreserveOnlyTerminationAndCounts() throws {
        typealias Receipt = SkydiveCodexActivity.Receipt
        #expect(
            Receipt(shellResult: "Exit code 0\n中") == .shell(termination: .exit(0), outputBytes: 3, truncated: false))
        #expect(Receipt(shellResult: "Signal 9\n") == .shell(termination: .signal(9), outputBytes: 0, truncated: false))
        #expect(
            Receipt(shellResult: "Timed out. Process group stopped.\n")
                == .shell(termination: .timeout, outputBytes: 0, truncated: false))
        #expect(Receipt(shellResult: "malformed\nExit code 0\n") == nil)
        let body = "Exit code 0\nnever record this"
        let receipt = try #require(Receipt(shellResult: "Exit code 7 (output truncated)\n" + body))
        #expect(receipt == .shell(termination: .exit(7), outputBytes: body.utf8.count, truncated: true))
        let chat = SkydiveLiveChat()
        chat.startArchive()
        let turn = SkydiveLiveTurn(chat: chat)
        let shell = UUID()
        let search = UUID()
        turn.update(.init(id: shell, tool: .shell, state: .started))
        turn.update(.init(id: search, tool: .search, state: .started))
        turn.update(.init(id: search, tool: .search, state: .returned, receipt: .search(sources: 4)))
        let end = SkydiveCodexActivity(id: shell, tool: .shell, state: .failed, receipt: receipt)
        let wire = try JSONEncoder().encode(end)
        #expect(!String(decoding: wire, as: UTF8.self).contains("never record this"))
        turn.update(try JSONDecoder().decode(SkydiveCodexActivity.self, from: wire))
        let other = UUID()
        turn.update(.init(id: other, tool: .search, state: .started))
        turn.update(.init(id: other, tool: .search, state: .returned, receipt: .search(sources: nil)))
        let rows = chat.finishArchive()
        try #require(rows.count == 3)
        let status = try #require(rows.first?.outputSummary)
        #expect(status.contains("7") && status.contains(String(body.utf8.count)))
        #expect(status.contains(L10n.text("输出已截断", "Output truncated")) && !status.contains("never record this"))
        #expect(rows[1].outputSummary == L10n.text("返回了 4 个来源。", "Returned 4 sources."))
        #expect(rows[2].outputSummary == L10n.text("服务商未返回可展示的来源。", "The provider returned no sources to display."))
    }

    @Test func liveToolOutputIsBoundToItsCallAndOnlyMetadataIsArchived() throws {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        let turn = SkydiveLiveTurn(chat: chat)
        turn.begin("desktop_snapshot")
        let row = try #require(chat.entries.last)
        #expect(row.state == .running && row.outputPreview == nil && row.outputSummary == nil)
        let nested = chat.begin("desktop_list_windows")
        chat.end(nested, status: "Returned", outputSummary: "2 items")
        turn.completeAction(.verified("@s3:e5 button Release notes [can click]\n@s3:e6 token=hidden-value"))
        #expect(row.outputPreview?.contains("Release notes") == true)
        #expect(row.outputPreview?.contains("hidden-value") == false)
        #expect(row.outputSummary == L10n.text("返回了 2 个控件引用。", "Returned 2 control references."))
        turn.begin("desktop_batch")
        turn.completeAction(
            .delivered(
                #"{"status":"partial","results":[[0,"click","delivered_verified"],[1,"click","not_delivered","STALE_REF"]],"controls":"visible label"}"#
            ))
        #expect(chat.entries.last?.outputPreview?.contains("STALE_REF") == true)
        turn.begin("desktop_screenshot")
        turn.completeAction(.screenshot(Data("binary-body".utf8)))
        #expect(chat.entries.last?.outputPreview == nil)
        #expect(chat.entries.last?.outputSummary?.contains("11") == true)
        turn.begin("desktop_press")
        turn.completeAction(.retryableObservation("PROCESS_FOCUS never echo this"))
        #expect(chat.entries.last?.outputSummary == "PROCESS_FOCUS")
        #expect(chat.entries.last?.outputPreview == nil)
        turn.begin("desktop_click")
        chat.cancel()
        turn.completeAction(.verified("late result"))
        #expect(chat.entries.last?.outputPreview == nil && chat.entries.last?.outputSummary == nil)

        let data = try JSONEncoder().encode(chat.finishArchive())
        let encoded = String(decoding: data, as: UTF8.self)
        for marker in [
            "Release notes", "hidden-value", "visible label", "binary-body", "never echo this", "late result",
        ] {
            #expect(!encoded.contains(marker))
        }
        let rows = try JSONDecoder().decode([SkydiveChatRecord.Row].self, from: data)
        let restored = rows.map(SkydiveLiveChat.Entry.init(record:))
        #expect(restored.allSatisfy { $0.outputPreview == nil })
        #expect(restored[1].outputSummary == "2 items")
        #expect(restored[2].outputSummary == "1. delivered_verified\n2. not_delivered · STALE_REF")
        #expect(restored.last?.outputSummary == nil)
    }

    @Test func windowCountsAndLocalExportsDoNotArchiveContents() throws {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        let turn = SkydiveLiveTurn(chat: chat)
        turn.begin("desktop_screenshot")
        let unavailable = try #require(
            turn.completeAction(.retryableObservation("No verified foreground image available.")))
        #expect(unavailable.state == .noResult && unavailable.activity == .observation)
        turn.begin("desktop_list_windows")
        let windows = #"[{"id":"w-78","visible":true,"accessible":true,"title":"Example title"},{"visible":false}]"#
        let listing = try #require(turn.completeAction(.verified(windows)))
        #expect(listing.outputSummary?.contains("2") == true && listing.outputSummary?.contains("1") == true)
        turn.begin("desktop_screenshot")
        let saved = try #require(turn.completeAction(.verified("Screenshot saved\n/tmp/sample.png")))
        #expect(saved.activity == .action)
        let data = try JSONEncoder().encode(chat.finishArchive())
        let archive = String(decoding: data, as: UTF8.self)
        for secret in ["Example title", "w-78", "sample.png"] {
            #expect(!archive.contains(secret))
        }
    }

    @Test func screenshotMissesKeepDistinctReasonsWithoutArchivingToolText() throws {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        let turn = SkydiveLiveTurn(chat: chat)
        let misses = [
            "PREVIEW_NO_REGION", "PREVIEW_NATIVE_OFF", "PREVIEW_COVERED", "PREVIEW_NOT_READY", "PREVIEW_BOUNDS",
        ]
        let codes = misses + ["PREVIEW_FOREGROUND", "PREVIEW_CHANGED"]
        for code in codes {
            turn.begin("desktop_screenshot")
            let text = code + " private-window-title"
            let result: SkydiveOutcome = misses.contains(code) ? .retryableObservation(text) : .blocked(text)
            let row = try #require(turn.completeAction(result))
            #expect(row.state == (misses.contains(code) ? .noResult : .failed))
            #expect(row.activity == .observation)
            #expect(row.outputPreview == nil && row.outputSummary == code)
        }
        let data = try JSONEncoder().encode(chat.finishArchive())
        #expect(!String(decoding: data, as: UTF8.self).contains("private-window-title"))
        let rows = try JSONDecoder().decode([SkydiveChatRecord.Row].self, from: data)
        #expect(rows.compactMap(\.outputSummary) == codes)
        #expect(Set(rows.compactMap(\.diagnostic)).count == codes.count)
    }

    @Test func directKeyboardReceiptsShowUnverifiedDispatchWithoutTheWindowID() throws {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        let turn = SkydiveLiveTurn(chat: chat)
        let receipts = [
            ("desktop_press", "Key dispatched to foreground window w-123. Effect unverified."),
            ("desktop_type", "Text dispatched to focused editor in window w-123. Effect unverified."),
            ("desktop_type", "Literal keyboard input dispatched to w-123. Effect unverified."),
        ]
        let unverified = L10n.text("效果待核实。", "Effect unverified.")
        for (tool, receipt) in receipts {
            turn.begin(tool)
            let row = try #require(turn.completeAction(.delivered(receipt)))
            #expect(row.state == .dispatched)
            #expect(row.outputPreview == nil)
            let summary = try #require(row.outputSummary)
            #expect(summary.hasSuffix(unverified) && !summary.contains("w-123"))
            #expect(summary.contains(tool == "desktop_press" ? L10n.text("按键", "Key") : L10n.text("文本", "Text")))
        }
        let archive = chat.finishArchive()
        #expect(archive.map(\.outputSummary) == chat.entries.map(\.outputSummary))
        let key = receipts[0].1
        #expect(SkydiveToolOutput(.uncertain(key), tool: "desktop_press").preview == key)
        #expect(SkydiveToolOutput(.delivered(key), tool: "desktop_type").preview == key)
    }

    @Test func pointerRejectionsExplainWhyNoInputWasSentInLiveAndSavedResults() throws {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        let turn = SkydiveLiveTurn(chat: chat)
        let unbound = "No input sent. Unbound coordinates. Private frame data"
        let repeated = "The same spot was clicked and a later frame still looks identical. Private frame data"
        let reasons: [SkydiveOutcome] = [
            .displacedPointer, .retryableObservation(unbound), .retryableObservation(repeated),
        ]
        for reason in reasons {
            turn.begin("desktop_mouse_click")
            let row = try #require(turn.completeAction(reason))
            let message = try #require(row.diagnostic)
            #expect(row.state == .notExecuted && row.outputPreview == nil)
            #expect(row.outputSummary == message && !message.contains("Private"))
        }
        let archive = chat.finishArchive()
        #expect(Set(archive.compactMap(\.outputSummary)).count == reasons.count)
        #expect(archive.map(\.outputSummary) == chat.entries.map(\.diagnostic))
        let observation = SkydiveToolOutput(.verified(unbound), tool: "desktop_get")
        #expect(observation.preview == SkydiveToolArguments.outputPreview(unbound))
        #expect(observation.summary != SkydiveToolDiagnostic.pointerPreflight(unbound))
    }

    @Test func outputFilteringBoundsUntrustedTextWithoutSavingIt() throws {
        let chat = SkydiveLiveChat()
        let turn = SkydiveLiveTurn(chat: chat)
        turn.begin("desktop_get")
        let json = #"{"result":{"count":3,"password":"hidden","image":"binary-body","reasoning":"internal"}}"#
        let output = try #require(turn.completeAction(.verified(json))?.outputPreview)
        #expect(output.contains("count") && output.contains("3"))
        #expect(!output.contains("hidden") && !output.contains("binary-body") && !output.contains("internal"))
        #expect(SkydiveToolArguments.outputPreview("Changed\n" + json)?.contains("binary-body") == false)
        #expect(SkydiveToolArguments.outputPreview(#"{"token":"truncated"#) == nil)
        let long = String(repeating: "示例内容\n", count: 500)
        turn.begin("desktop_snapshot")
        let limited = try #require(turn.completeAction(.verified(long))?.outputPreview)
        #expect(limited.utf8.count <= 4096 && limited.hasSuffix("…") && limited.contains("示例内容"))
        turn.begin("desktop_get")
        #expect(turn.completeAction(.verified(""))?.outputSummary != nil)
        #expect(chat.finishArchive().isEmpty)
    }

    @Test func selectedPlanPathPersistsSeparatelyFromNestedCallsAndParallelHints() throws {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        let live = SkydiveLiveTurn(chat: chat)
        let id = UUID()
        live.updatePlan(id, .started(arguments: #"{"steps":[]}"#))
        live.updatePlan(id, .step(number: 1, operation: "branch → otherwise"))
        live.begin("desktop_snapshot", arguments: Data("{}".utf8))
        let advice = UUID()
        chat.parallel(.init(id: advice, kind: .continuation, state: .started, detail: "desktop_plan"))
        chat.parallel(.init(id: advice, kind: .continuation, state: .ready, milliseconds: 65))
        live.completeAction(.verified("private labels"))
        live.updatePlan(id, .step(number: 2, operation: "click"))
        live.updatePlan(id, .step(number: 2, operation: "click → skip"))
        live.updatePlan(id, .finished(failed: false))
        let restored = chat.finishArchive().map(SkydiveLiveChat.Entry.init(record:))
        try #require(restored.count == 3)
        #expect(restored[0].text == "desktop_plan" && restored[0].state == .completed)
        #expect(restored[0].diagnostic == "1. branch → otherwise\n2. click → skip")
        #expect(restored[1].state == .observed && restored[1].arguments == "{}")
        #expect(restored[2].state == .noResult && restored[2].detail == "desktop_plan")
        #expect(restored[2].milliseconds == 65)
    }

    @Test func toolPreviewsRoundTripWithLateArgumentsAndOlderRows() throws {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        let turn = SkydiveLiveTurn(chat: chat)
        turn.begin("desktop_click", arguments: Data(#"{"ref_id":"@s3:e2","token":"hidden-value"}"#.utf8))
        turn.completeAction(.delivered("private result"))
        let id = UUID()
        turn.update(.init(id: id, tool: .search, state: .started))
        let query = SkydiveToolArguments.preview(.search, value: "release notes")
        turn.update(.init(id: id, tool: .search, state: .returned, arguments: query))
        turn.begin("desktop_snapshot")
        turn.completeAction(.verified("private observation"))
        let bytes = try JSONEncoder().encode(chat.finishArchive())
        let decoded = try JSONDecoder().decode([SkydiveChatRecord.Row].self, from: bytes)
        let entries = decoded.map(SkydiveLiveChat.Entry.init(record:))
        try #require(entries.count == 3)
        #expect(entries[0].arguments?.contains("@s3:e2") == true)
        #expect(entries[1].arguments?.contains("release notes") == true)
        #expect(entries[1].outputSummary == nil && entries[1].outputPreview == nil)
        #expect(entries[2].arguments == nil)
        let text = String(decoding: bytes, as: UTF8.self)
        #expect(
            !text.contains("hidden-value") && !text.contains("private result") && !text.contains("private observation"))
    }

    @Test func archiveSurvivesViewportEvictionAndRelaunchWithoutExecuting() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let suite = "openhoot.history.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            try? FileManager.default.removeItem(at: home)
            defaults.removePersistentDomain(forName: suite)
        }
        let store = SkydiveChatStore(home: home)
        let state = SkydivePresentation()
        state.load(from: defaults)
        let history = state.history
        history.connect(save: store.save, load: store.loadReport, delete: store.delete)
        state.setCodexModel(.init(id: "example-fast", name: "Demo", efforts: ["low"], supportsFast: true))
        let session = UUID()
        state.beginSession(session)
        state.phase = .listening
        state.transcribing("Draft")
        state.transcribed("核对一份文档")
        let command = UUID()
        state.chat.commandID = command
        state.associateSpeech("核对一份文档")
        let live = SkydiveLiveTurn(chat: state.chat)
        live.begin("desktop_click", arguments: Data(#"{"ref_id":"@s6:e8"}"#.utf8))
        live.completeAction(.retryableObservation("RAW_PRIVATE_VALUE"))
        for _ in 0..<205 {
            live.begin("desktop_snapshot")
            live.completeAction(.verified("RAW_AX_TREE"))
        }
        live.finish("Updated")
        state.chat.transcribing("Unfinished speech")
        #expect(state.chat.entries.count == 200)
        state.phase = .off
        history.flush()
        #expect(state.chat.entries.isEmpty)
        let records = try store.load()
        let item = try #require(records.first)
        #expect(records.count == 1 && item.id == session)
        #expect(item.provider == .codex)
        #expect(item.model == "example-fast" && item.fast && item.effort == "low")
        #expect(item.entries.count == 208)
        #expect(item.entries.first?.text == "核对一份文档")
        #expect(item.entries.last?.text == "Updated")
        #expect(item.entries.allSatisfy { $0.commandID == command })
        for entry in item.entries {
            #expect((entry.startOffsetMS ?? -1) >= 0)
            #expect((entry.endOffsetMS ?? -1) >= (entry.startOffsetMS ?? 0))
        }
        let encoded = String(decoding: try JSONEncoder().encode(item), as: UTF8.self)
        #expect(!encoded.contains("RAW_") && !encoded.contains("Draft") && !encoded.contains("Unfinished speech"))

        let restored = SkydivePresentation()
        restored.load(from: defaults)
        restored.onPrepare = { Issue.record("Opening history started an agent") }
        restored.history.connect(save: store.save, load: store.loadReport, delete: store.delete)
        restored.history.refresh()
        try await wait { !restored.history.loading }
        #expect(restored.history.matching("核对").first == item)
        #expect(restored.history.matching("updated").first == item)
        #expect(restored.history.matching("CLICK").first == item)
        #expect(restored.history.matching("@s6:e8").first == item)
        #expect(restored.history.matching("RAW_AX_TREE").isEmpty)
        #expect(restored.history.entries(for: item)[1].state == .notExecuted)
        #expect(!restored.active && restored.chat.entries.isEmpty)
        restored.history.setSavingEnabled(false)
        restored.beginSession(UUID())
        restored.chat.recognized("Ignored")
        let transient = SkydiveLiveTurn(chat: restored.chat)
        transient.begin("desktop_get")
        #expect(transient.completeAction(.verified("Live only"))?.outputPreview == "Live only")
        restored.phase = .off
        restored.history.flush()
        #expect(try store.load() == records)
        let reopened = SkydivePresentation()
        reopened.load(from: defaults)
        #expect(!reopened.history.savingEnabled)
        restored.history.delete(item.id)
        try await wait { restored.history.records.isEmpty }
        #expect(try store.load().isEmpty)
    }

    @Test func failureIndexDistinguishesRecoveredStepsFromIncompleteTasks() async throws {
        func record(_ name: String, failed: Bool) -> SkydiveChatRecord {
            let live = SkydiveLiveChat()
            live.startArchive()
            live.recognized(name)
            for _ in 0..<2 { live.end(live.begin("desktop_find"), status: "Miss", failed: true) }
            let turn = SkydiveLiveTurn(chat: live)
            turn.begin("desktop_type")
            turn.completeAction(.partialInput(confirmed: 1, requested: 2))
            turn.begin("desktop_click")
            turn.completeAction(.delivered("ok"))
            let last = live.begin("desktop_snapshot")
            live.end(last, status: "Observed")
            if failed { live.markTaskFailed(at: last) }
            live.begin("desktop_drag")
            live.cancel()
            return .init(
                id: UUID(), startedAt: .now, endedAt: .now, model: "example", effort: "low", fast: true,
                entries: live.finishArchive())
        }
        let recovered = record("Recovered", failed: false)
        let incomplete = record("Unfinished", failed: true)
        let history = SkydiveChatHistory()
        history.connect(
            save: { _ in Issue.record("Unexpected save") }, load: { ([recovered, incomplete], 0) }, delete: { _ in })
        history.refresh()
        try await wait { !history.loading }
        let affected: Set<UUID> = [recovered.id, incomplete.id]
        #expect(history.cases.steps == ["desktop_find": affected, "desktop_type": affected])
        #expect(history.matching("", filter: .incomplete) == [incomplete])
        #expect(history.matching("recovered", filter: .step("desktop_find")) == [recovered])
        #expect(history.matching("recovered", filter: .incomplete).isEmpty)
        history.delete(incomplete.id)
        try await wait { history.records == [recovered] }
        #expect(history.cases.incomplete.isEmpty)
        #expect(history.cases.steps["desktop_find"] == [recovered.id])
    }

    @Test func failedSavesRemainReadableAndEmptySessionsDoNotWrite() async throws {
        let history = SkydiveChatHistory()
        history.connect(save: { _ in throw CocoaError(.fileWriteNoPermission) }, load: { ([], 0) }, delete: { _ in })
        let state = SkydiveLiveChat()
        history.begin(UUID(), provider: .codex, selection: .init(), chat: state)
        history.finish(chat: state)
        state.clear()
        history.begin(UUID(), provider: .openRouter, selection: .init(), chat: state)
        state.recognized("Check")
        _ = state.begin("desktop_find")
        history.finish(chat: state)
        history.refresh()
        try await wait { !history.loading }
        #expect(history.error != nil)
        #expect(history.records.count == 1)
        #expect(history.records.first?.entries.last?.state == "cancelled")
        #expect(history.matching("openrouter").first?.provider == .openRouter)
    }

    private func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .milliseconds(750)
        while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        #expect(condition())
    }
}
