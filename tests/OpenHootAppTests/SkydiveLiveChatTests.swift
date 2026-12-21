import AppKit
import Observation
import SwiftUI
import Synchronization
import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct SkydiveLiveChatTests {
    @Test func extensionStatusUpdatesOnlyTheContextAndExcludesPageContents() {
        let chat = SkydiveLiveChat()
        let turn = SkydiveLiveTurn(chat: chat)
        turn.observedApp("Browser", webStatus: "waiting")
        turn.begin("desktop_click")
        turn.updateBrowser(
            .init(
                id: UUID(), app: "Browser", focus: "group", isBrowser: true,
                webControls: "Private", webStatus: "ready:4"))
        #expect(chat.entries.count == 2)
        #expect(chat.entries.first?.status?.contains("4") == true)
        #expect(chat.entries.first?.outputSummary == chat.entries.first?.status)
        #expect(chat.entries.last?.state == .running)
        turn.observedApp("Browser", webStatus: "ready:Private")
        #expect(chat.entries.last?.status == "Browser")
        for code in ["WEB_STALE", "WEB_OCCLUDED", "WEB_TARGET", "WEB_TIMEOUT"] {
            #expect(SkydiveToolDiagnostic.reason(code) != nil)
        }
    }

    @Test func visualCheckShowsEarlyTargetsAndBackgroundWorkWithoutDuplicatingCalls() {
        let chat = SkydiveLiveChat()
        chat.commandID = UUID()
        chat.visualAnswer(
            number: 3, question: "Where?", answer: "Input", milliseconds: 940, failed: false,
            delivery: .progressive(firstTargetsMS: 350))
        chat.visualAnswer(
            number: 4, question: "Changes?", answer: "Menu", milliseconds: 550, failed: false,
            delivery: .background)
        chat.visualAnswer(
            number: 5, question: "Changes?", answer: "", milliseconds: 110, failed: false,
            delivery: .superseded)
        #expect(chat.entries.map(\.milliseconds) == [940, 550, 110])
        #expect(chat.entries.first?.detail?.contains("350 ms") == true)
        #expect(chat.entries.first?.status == L10n.text("画面 #3", "Frame #3"))
        #expect(chat.entries[1].detail == L10n.text("主动观察", "Proactive observation"))
        #expect(chat.entries.last?.state == .noResult && chat.entries.last?.outputSummary == nil)
        chat.visualAnswer(
            number: 6, question: "Changes?", answer: "No change", milliseconds: 80, failed: false,
            delivery: .contextOnly)
        #expect(chat.entries.last?.detail == L10n.text("仅补充上下文", "Context only"))
        #expect(chat.entries.last?.outputSummary?.contains("No change") == true)
    }

    @Test func decisionTimeIsSeparateFromTheObserverAndActualInput() {
        let chat = SkydiveLiveChat()
        let decision = UUID()
        let review = UUID()
        chat.parallel(.init(id: decision, kind: .control, state: .started))
        chat.parallel(.init(id: review, kind: .review, state: .started))
        chat.parallel(.init(id: decision, kind: .control, state: .used, detail: "reassess", milliseconds: 905))
        chat.parallel(.init(id: review, kind: .review, state: .discarded, detail: "timeout", milliseconds: 4000))
        #expect(chat.entries.map(\.kind) == [.step, .parallel])
        #expect(chat.entries.map(\.milliseconds) == [905, 4000])
        #expect(chat.entries.first?.status == L10n.text("调整策略", "Reassess strategy"))
        #expect(chat.entries.last?.detail == L10n.text("判断超时", "Decision timed out"))
        #expect(chat.entries.allSatisfy { $0.activity == nil })
    }

    @Test func nativeActivityTracksOverlapsAndFinishesOnTheMatchingItem() {
        let chat = SkydiveLiveChat()
        let live = SkydiveLiveTurn(chat: chat)
        let shell = UUID()
        let search = UUID()
        live.begin("GPT-6.1 Terra")
        live.update(.init(id: shell, tool: .shell, state: .started))
        live.update(.init(id: search, tool: .search, state: .started))
        #expect(live.activeNativeTool == "web_search")
        live.update(.init(id: search, tool: .search, state: .returned))
        #expect(live.activeNativeTool == "Shell")
        live.update(.init(id: shell, tool: .shell, state: .failed))
        live.finish("OK")
        #expect(live.activeNativeTool == nil)
        #expect(chat.entries.map(\.state) == [.completed, .failed, .observed, .completed])
        #expect(chat.entries[2].activity == .observation)
    }

    @Test func emptyLookupsStayNeutralUntilAnActionRuns() {
        let chat = SkydiveLiveChat()
        let turn = SkydiveLiveTurn(chat: chat)
        let onlyRead = L10n.text("仅查看，未操作", "Observed only")
        let acted = L10n.text("已执行操作", "Action taken")
        for _ in 0..<6 {
            turn.begin("GPT-6.1 Terra")
            turn.begin("desktop_find")
            turn.completeAction(.retryableObservation("Private result"))
        }
        turn.begin("GPT-6.1 Terra")
        let working = SkydiveConversationSteps(steps: chat.entries)
        #expect(working.state == .running)
        turn.begin("desktop_snapshot")
        turn.completeAction(.retryableObservation("Private result"))
        let missed = SkydiveConversationSteps(steps: chat.entries)
        #expect(chat.entries.filter { $0.state == .noResult }.count == 7)
        #expect(chat.entries.allSatisfy { $0.state != .failed && $0.status != "Private result" })
        #expect(missed.state == .noResult && missed.summary(missed.state).contains(onlyRead))

        turn.begin("GPT-6.1 Terra")
        turn.begin("desktop_find")
        turn.completeAction(.verified("Private result"))
        let found = SkydiveConversationSteps(steps: chat.entries)
        #expect(found.state == .observed && found.summary(found.state).contains(onlyRead))
        turn.begin("GPT-6.1 Terra")
        turn.begin("desktop_click")
        turn.completeAction(.verified("Private result"))
        turn.begin("GPT-6.1 Terra")
        turn.finish("")
        let clicked = SkydiveConversationSteps(steps: chat.entries)
        let summary = clicked.summary(clicked.state)
        #expect(clicked.state == .completed && summary.contains(acted))
        #expect(!summary.contains(onlyRead) && !summary.contains("Private result"))
    }

    @Test func codexVisionDoesNotImplyAnAction() {
        let chat = SkydiveLiveChat()
        let turn = SkydiveLiveTurn(chat: chat)
        turn.begin("GPT-6.1 Terra")
        turn.begin("desktop_screenshot")
        turn.completeAction(.screenshot(Data()))
        let observed = SkydiveConversationSteps(steps: chat.entries)
        #expect(observed.summary(observed.state).contains(L10n.text("仅查看，未操作", "Observed only")))
        turn.begin("GPT-6.1 Terra")
        turn.begin("desktop_permissions")
        turn.completeAction(.verified("Private result"))
        let permissions = SkydiveConversationSteps(steps: chat.entries)
        #expect(permissions.summary(permissions.state) == L10n.text("4 个步骤", "4 steps"))
    }

    @Test func rejectedActionsReadErrorsAndUnknownEffectsStayDistinct() {
        for (name, result, expected) in [
            (
                "desktop_type", SkydiveOutcome.retryableObservation("Stale reference"),
                SkydiveLiveChat.Entry.State.notExecuted
            ),
            ("desktop_find", .blocked("Unavailable"), .failed),
            ("desktop_click", .uncertain("Unconfirmed"), .uncertain),
            ("desktop_press", .delivered("Unverified"), .dispatched),
            ("desktop_type", .focusOnly("Focus requested"), .notExecuted),
        ] {
            let chat = SkydiveLiveChat()
            let turn = SkydiveLiveTurn(chat: chat)
            turn.begin("desktop_find")
            turn.completeAction(.retryableObservation("Private result"))
            turn.begin(name)
            turn.completeAction(result)
            let steps = SkydiveConversationSteps(steps: chat.entries)
            #expect(steps.state == expected && chat.entries.last?.state == expected)
            #expect(!steps.summary(steps.state).contains(L10n.text("已执行操作", "Action taken")))
        }
    }

    @Test func actionOutcomesSurviveTheFinalReplyAndStayOutOfTheNextTurn() throws {
        let chat = SkydivePresentation().chat
        for (result, status, state) in [
            (
                SkydiveOutcome.blocked("Rejected"), L10n.text("未执行", "Not executed"),
                SkydiveLiveChat.Entry.State.notExecuted
            ),
            (.uncertain("Check launch"), L10n.text("送达情况未知", "Delivery unknown"), .uncertain),
        ] {
            let turn = SkydiveLiveTurn(chat: chat)
            turn.begin("desktop_batch")
            let launch = chat.begin("desktop_launch")
            chat.end(launch, status: "Failed", failed: true, milliseconds: 21)
            turn.completeAction(result)
            turn.finish("Check the app")
            #expect(chat.entries.suffix(3).first?.status == status)
            #expect(chat.entries.suffix(3).map(\.state) == [state, .failed, .completed])
            #expect(chat.entries.dropLast().last?.milliseconds == 21)
        }
        let next = SkydiveLiveTurn(chat: chat)
        next.begin("GPT-6.1 Terra")
        chat.responding("First")
        let response = try #require(chat.entries.last)
        next.finish("First reply")
        #expect(chat.entries.dropLast().last?.state == .completed)
        #expect(response === chat.entries.last && response.text == "First reply")
        let failed = SkydiveLiveTurn(chat: chat)
        failed.begin("GPT-6.1 Terra")
        failed.finish("Unavailable", failed: true)
        #expect(chat.entries.dropLast().last?.state == .failed)
        #expect(chat.entries.dropLast().last?.status == L10n.text("失败", "Failed"))
    }

    @Test func interruptedBatchShowsTheDispatchedPrefixWithoutClaimingSuccess() throws {
        let turn = SkydiveLiveTurn(chat: SkydiveLiveChat())
        turn.begin("desktop_batch")
        let entry = try #require(turn.completeAction(.interruptedBatch(completed: 1, total: 3)))
        #expect(entry.state == .dispatched)
        #expect(entry.status?.contains("1/3") == true)
        #expect(entry.outputSummary?.contains("1/3") == true)
        #expect(entry.diagnostic != nil)
    }

    @Test func contextAndReadOnlyBatchAreNeverReportedAsCompletedActions() {
        let chat = SkydiveLiveChat()
        let live = SkydiveLiveTurn(chat: chat)
        live.observedApp("Example")
        live.begin("GPT-6.1 Terra")
        live.begin("desktop_batch")
        live.completeAction(.verified(#"{"status":"no_write","results":[[0,"find","observed"]],"controls":"private"}"#))
        live.finish("")
        let steps = SkydiveConversationSteps(steps: chat.entries)
        #expect(steps.state == .observed)
        #expect(steps.summary(steps.state) == L10n.text("仅查看，未操作 · 3 个步骤", "Observed only · 3 steps"))
        #expect(chat.entries.allSatisfy { $0.diagnostic == nil && !$0.text.contains("private") })
    }

    @Test func aForwardedObservationDoesNotClaimThePlannerActedOnIt() {
        let chat = SkydiveLiveChat()
        let id = UUID()
        chat.parallel(.init(id: id, kind: .review, state: .started))
        chat.parallel(.init(id: id, kind: .review, state: .used, detail: "finding"))
        #expect(chat.entries.first?.status == L10n.text("已传给决策模型", "Passed to the decision model"))
    }

    @Test func onlyAdoptedControlsShowAPrefetchedRead() throws {
        let chat = SkydiveLiveChat()
        let live = SkydiveLiveTurn(chat: chat)
        let id = UUID()
        chat.parallel(.init(id: id, kind: .prefetch, state: .started, detail: "Example"))
        let row = try #require(chat.entries.first)
        #expect(row.kind == .parallel && row.state == .running && row.commandID == nil)
        chat.parallel(.init(id: id, kind: .prefetch, state: .ready, milliseconds: 81))
        #expect(row.status == L10n.text("已就绪", "Ready") && row.commandID == nil)
        chat.commandID = UUID()
        live.observedApp("Example")
        chat.parallel(.init(id: id, kind: .prefetch, state: .used))
        #expect(row.status == L10n.text("主任务已采用", "Used by main task") && row.commandID == chat.commandID)
        #expect(row.detail == "Example" && row.milliseconds == 81)
        #expect(chat.entries.map(\.kind) == [.parallel, .step] && chat.entries.last?.text == "desktop_context")
    }

    @Test func onlyAttestedReadbackReconcilesTheCurrentTypingRow() {
        let chat = SkydiveLiveChat()
        let live = SkydiveLiveTurn(chat: chat)
        live.begin("desktop_click")
        live.completeAction(.uncertain("private"))
        live.begin("desktop_type")
        live.completeAction(.uncertain("TIMEOUT"))
        #expect(chat.entries[1].diagnostic == L10n.text("工具请求超时。", "The tool request timed out."))
        live.begin("desktop_snapshot")
        live.completeAction(.verified("[value matches last input]"))
        #expect(chat.entries[1].state == .uncertain)
        live.begin("desktop_snapshot")
        live.completeAction(.inputObserved("private"))
        #expect(chat.entries[0].state == .uncertain)
        #expect(chat.entries[1].state == .completed && chat.entries[1].diagnostic == nil)
        #expect(chat.entries[1].status == L10n.text("文字已核实", "Text verified"))
        #expect(chat.entries.last?.state == .observed)
        #expect(!chat.entries.contains { $0.status?.contains("private") == true })
    }

    @Test func focusTimeoutSurvivesLaterReadsAndAFailedTurnDoesNotRewriteReceipts() {
        let chat = SkydiveLiveChat()
        let live = SkydiveLiveTurn(chat: chat)
        live.begin("desktop_click")
        live.completeAction(.verified("private"))
        live.begin("desktop_type")
        live.completeAction(.focusOnly("private"))
        live.begin("desktop_snapshot")
        live.completeAction(.verified("private"))
        live.begin("GPT-6.1 Terra")
        live.finish("")
        let group = SkydiveConversationSteps(steps: chat.entries)
        #expect(group.state == .notExecuted)
        #expect(!group.summary(group.state).contains(L10n.text("已执行操作", "Action taken")))
        #expect(chat.entries[1].diagnostic?.contains("private") == false)

        let next = SkydiveLiveTurn(chat: chat)
        next.begin("desktop_press")
        next.completeAction(.verified("private"))
        next.finish("Incomplete", failed: true)
        let last = SkydiveConversationSteps(steps: Array(chat.entries.suffix(2).prefix(1)))
        #expect(last.steps.first?.state == .completed)
        #expect(last.state == .failed && last.summary(last.state) == L10n.text("任务未完成", "Task incomplete"))
        #expect(group.state == .notExecuted)
    }

    @Test func reasonsUseOnlyKnownCodesAndNeverDisplayPayloads() throws {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        let live = SkydiveLiveTurn(chat: chat)
        let secret = "private body /Users/example/file.txt"
        let codes = [
            "TARGET_OCCLUDED", "TARGET_HIT_UNKNOWN", "TARGET_HIDDEN", "TARGET_UNSTABLE", "TARGET_DISABLED",
            "TARGET_NOT_EDITABLE", "TARGET_ACTION_UNSUPPORTED", "STALE_REF",
        ]
        for code in codes {
            live.begin("desktop_click")
            live.completeAction(.retryableObservation(code + " " + secret))
        }
        #expect(Set(chat.entries.compactMap(\.diagnostic)).count == codes.count)
        live.begin("desktop_press")
        live.completeAction(.retryableObservation("PROCESS_FOCUS " + secret))
        #expect(chat.entries.last?.state == .notExecuted)
        #expect(
            chat.entries.last?.diagnostic
                == L10n.text("未能确认应用的键盘焦点，未发送按键。", "Couldn’t verify keyboard focus in the app. No keys were sent."))
        let keyChecks = [
            "KEY_DISPATCH_BLOCKED", "KEY_TARGET_CHANGED", "KEY_DRAFT_UNREADABLE", "KEY_DRAFT_MISMATCH",
            "KEY_DRAFT_UNBOUND",
        ]
        for code in keyChecks {
            live.begin("desktop_press")
            live.completeAction(.retryableObservation(code + " " + secret))
            #expect(chat.entries.last?.state == .notExecuted)
        }
        #expect(Set(chat.entries.suffix(keyChecks.count).compactMap(\.diagnostic)).count == keyChecks.count)
        live.begin("desktop_mouse_click")
        live.completeAction(.retryableObservation("Invalid image coordinates or mixed spaces. " + secret))
        #expect(
            chat.entries.last?.diagnostic
                == L10n.text(
                    "图像坐标越界，或混用了不同的坐标系。", "Image coordinates were out of range or mixed with screen coordinates."))
        live.begin("desktop_click")
        live.completeAction(.blocked("UNKNOWN_REASON " + secret))
        #expect(chat.entries.last?.diagnostic == L10n.text("工具没有提供可显示的原因。", "The tool provided no shareable reason."))
        live.begin("desktop_type")
        live.completeAction(.uncertain("TARGET_OCCLUDED " + secret))
        #expect(chat.entries.last?.diagnostic != chat.entries.first?.diagnostic)
        live.begin("desktop_batch")
        live.completeAction(
            .delivered(
                #"{"status":"partial","results":[[0,"click","delivered_verified"],[1,"private","not_delivered","STALE_REF"]],"controls":"private"}"#
            ))
        #expect(chat.entries.last?.state == .dispatched)
        #expect(
            chat.entries.last?.diagnostic
                == L10n.text("批次第 2 步。控件引用已过期。", "Batch step 2. The control reference expired."))
        for row in chat.entries {
            let reason = try #require(row.diagnostic)
            #expect(!reason.contains("private") && !reason.contains("/Users") && !row.text.contains("private"))
        }
        let saved = chat.finishArchive().map(SkydiveLiveChat.Entry.init(record:))
        #expect(saved.map(\.diagnostic) == chat.entries.map(\.diagnostic))
    }

    @Test func streamingReplacesOnlyTheDraftAndKeepsItsRowIdentity() throws {
        let chat = SkydivePresentation().chat
        chat.transcribing("Open")
        let speech = try #require(chat.entries.first)
        chat.transcribing("Open cal")
        #expect(speech.kind == .user && speech.state == .running && speech.text == "Open cal")
        chat.recognized("Open Calendar")
        #expect(chat.entries.count == 1 && speech.text == "Open Calendar" && speech.state == .completed)
        chat.transcribing("Dropped partial")
        chat.transcribing("")
        #expect(chat.entries.map(\.id) == [speech.id])

        chat.responding("Op")
        let answer = try #require(chat.entries.last)
        let listChanged = Mutex(false)
        withObservationTracking {
            _ = chat.entries.count
        } onChange: {
            listChanged.withLock { $0 = true }
        }
        chat.responding("Opening")
        #expect(answer.kind == .assistant && answer.state == .running && answer.text == "Opening")
        chat.reply("Calendar is open.")
        let invalidated = listChanged.withLock { $0 }
        #expect(!invalidated)
        #expect(answer.state == .completed && answer.text == "Calendar is open.")
        chat.responding("Discard me")
        chat.reply("")
        chat.reply("")
        #expect(chat.entries.map(\.id) == [speech.id, answer.id])
    }

    @Test func aQueuedCommandCannotClaimTheNextDraftOrRepeatItsOwnSpeech() throws {
        let session = SkydivePresentation()
        session.phase = .listening
        session.showResult("Old result")
        session.transcribed("First")
        #expect(session.detail == nil)
        session.resetStatus()
        session.phase = .understanding
        session.associateSpeech("First")
        session.transcribing("Que")
        let queued = try #require(session.chat.entries.last)
        session.transcribed("Queued")
        session.transcribing("")
        session.transcribing("Third draft")
        let next = try #require(session.chat.entries.last)
        #expect(queued.state == .completed && queued.text == "Queued")
        #expect(session.currentSpeech?.text == "First")
        #expect(SkydiveStatusLine.current(session)?.text == "Third draft")
        session.chat.cancel(preservingDraft: true)
        session.resetStatus()
        #expect(session.currentSpeech == nil)
        #expect(SkydiveStatusLine.current(session)?.text == "Third draft")
        session.associateSpeech("Queued")
        session.associateSpeech("Queued")
        #expect(session.currentSpeech === queued)
        #expect(next.state == .running && next.text == "Third draft")
        #expect(session.chat.entries.map(\.text) == ["First", "Queued", "Third draft"])
        session.phase = .listening
        session.showResult("Earlier reply")
        #expect(session.speaking == "Third draft" && session.detail == nil)
        session.transcribed("Queued")
        session.transcribing("")
        #expect(next.state == .completed && next !== queued)
        #expect(session.chat.entries.map(\.text) == ["First", "Queued", "Queued"])
        session.resetStatus()
        session.phase = .understanding
        session.associateSpeech("Queued\nQueued")
        #expect(session.currentSpeech === next)
    }

    @Test func repeatedSpeechKeepsEachCommandsOwnArchivedRow() {
        let session = SkydivePresentation()
        let chat = session.chat
        session.phase = .codex
        chat.startArchive()
        session.transcribed("Ignored")
        session.transcribing("Se")
        chat.reply("Earlier reply")
        session.transcribed("Select")
        session.transcribed("Select")
        let first = UUID()
        let second = UUID()
        chat.commandID = first
        session.associateSpeech("Select")
        #expect(session.currentSpeech === chat.entries[1])
        chat.commandID = second
        session.associateSpeech("Select")
        #expect(session.currentSpeech === chat.entries[3])
        session.transcribed("Ignored")
        session.interrupt(.escape)
        session.transcribed("Ignored")
        chat.commandID = second
        session.associateSpeech("Ignored")
        let rows = chat.finishArchive().filter { $0.kind == "user" }
        #expect(rows.map(\.commandID) == [nil, first, second, nil, second])
        for row in rows {
            #expect((row.associatedOffsetMS == nil) == (row.commandID == nil))
            if let assigned = row.associatedOffsetMS { #expect(assigned >= (row.endOffsetMS ?? 0)) }
        }
    }

    @Test func continuousSpeechPrefersExactRowsAndAssociatesEachJoinedFragment() {
        let session = SkydivePresentation()
        session.phase = .codex
        let chat = session.chat
        let first = UUID()
        let second = UUID()
        session.transcribed("First\nSecond")
        session.transcribed("Second")
        session.transcribed("Third")
        chat.commandID = first
        session.associateSpeech("First\nSecond")
        #expect(session.currentSpeech === chat.entries.first)
        chat.commandID = second
        session.associateSpeech("Second\nThird")
        #expect(session.currentSpeech === chat.entries.last)
        #expect(chat.entries.map(\.commandID) == [first, second, second])
    }

    @Test func missedSpeechNeverBecomesACommandOrReplacesAStreamingAnswer() throws {
        let session = SkydivePresentation()
        session.phase = .codex
        session.chat.responding("First words")
        session.speechMissed()
        session.chat.reply("Full reply")
        let notice = try #require(session.chat.entries.last)
        #expect(notice.state == .noResult && notice.kind == .assistant)
        #expect(session.chat.entries.first?.text == "Full reply")
        session.phase = .listening
        session.showResult("Earlier error", failed: true)
        session.transcribing("Maybe")
        let draft = try #require(session.chat.entries.last)
        session.speechMissed()
        session.transcribing("")
        #expect(session.currentSpeech == nil && session.speaking == nil)
        #expect(session.line == notice.text && !session.resultFailed)
        #expect(draft.state == .noResult && draft.text == "Maybe")
        session.resetStatus()
        session.phase = .understanding
        session.associateSpeech("Maybe")
        #expect(session.currentSpeech == nil)
        session.transcribed("Continue")
        #expect(session.chat.entries.map(\.text) == ["Full reply", notice.text, "Maybe", "Continue"])
    }

    private func offscreenChat(_ session: SkydivePresentation) -> (NSWindow, NSView) {
        let view = SkydiveLiveChatView(session: session).frame(width: 390)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 420), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        return (window, host)
    }

    private func shows(_ text: String, in node: AnyObject) -> Bool {
        let value: Any? = node.accessibilityValue?()
        if value as? String == text || node.accessibilityLabel?() == text { return true }
        return (node.accessibilityChildren?() ?? []).contains { shows(text, in: $0 as AnyObject) }
    }

    @Test func milestonesAppearLiveWithoutAnArchiveOrFinalReply() async throws {
        let session = SkydivePresentation()
        session.phase = .understanding
        session.chat.commandID = UUID()
        session.showInference("Model")
        let (window, host) = offscreenChat(session)
        defer { window.contentView = nil }
        session.showProgress("[reassess] Input was not sent. Checking the target again.")
        let first = try #require(session.chat.entries.last?.text)
        try await waitForLayout(in: host, timeout: .milliseconds(300)) { shows(first, in: host) }
        session.showProgress("[ready] Target relocated. Using the current view.")
        let next = try #require(session.chat.entries.last?.text)
        try await waitForLayout(in: host, timeout: .milliseconds(300)) { shows(next, in: host) }
        #expect(first != next && shows(first, in: host) && shows(next, in: host))
        #expect(session.chat.finishArchive().isEmpty)
        #expect(!window.isVisible)
    }

    @Test func publicChecksKeepTheirEvidenceSeparateFromRepliesInLiveChatAndHistory() async throws {
        let session = SkydivePresentation()
        let chat = session.chat
        chat.startArchive()
        session.phase = .understanding
        chat.commandID = UUID()
        session.transcribed("Export the document")
        session.associateSpeech("Export the document")
        let question = "Is export available?"
        let answer = "Yes, in the File menu."
        let evidence = "Export is enabled."
        chat.reflection(question: question, answer: answer, evidence: evidence, milliseconds: 60, frame: 4)
        let row = try #require(chat.entries.last)
        #expect(row.kind == .reflection)
        let (window, host) = offscreenChat(session)
        defer { window.contentView = nil }
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            shows(question, in: host) && shows(answer, in: host)
        }
        #expect(shows(question, in: host) && shows(answer, in: host))
        #expect(shows(L10n.text("画面 #4", "Frame #4"), in: host))
        #expect(!shows(evidence, in: host))
        // Offscreen scroll views can expose selectable text but virtualize the
        // buttons. Exercise the same disclosure outside the scroll view.
        let card = NSHostingView(
            rootView: SkydiveEvidenceCheck(entry: row).environment(\.accessibilityEnabled, true))
        window.contentView = card
        let id = "skydive.chat.evidence.\(row.id)"
        try await waitForLayout(in: card, timeout: .milliseconds(200)) {
            accessibilityNode(id, in: card) != nil
        }
        let button = try #require(accessibilityNode(id, in: card))
        try #require(button.accessibilityPerformPress?() == true)
        try await waitForLayout(in: card, timeout: .milliseconds(200)) { shows(evidence, in: card) }
        #expect(shows(evidence, in: card))
        chat.reply("Exported.")
        let rows = chat.finishArchive()
        #expect(rows.map(\.kind) == ["user", "reflection", "assistant"])
        let saved = try #require(rows.first { $0.id == row.id })
        let restored = SkydiveLiveChat.Entry(record: saved)
        #expect(restored.text == question && restored.detail == answer && restored.outputSummary == evidence)
        #expect(restored.milliseconds == 60 && restored.status == row.status && restored.diagnostic == nil)
        #expect(!window.isVisible)
    }

    @Test func checksDiscardMissingOrUnsafeFieldsAndNeverGuessAFrame() {
        let chat = SkydiveLiveChat()
        func check(_ evidence: String) {
            chat.reflection(question: "Is it active?", answer: "Yes.", evidence: evidence, milliseconds: 20, frame: nil)
        }
        check("No active command.")
        chat.commandID = UUID()
        check("   ")
        check("Bearer synthetic-example")
        check("/Users/sample/file")
        check("A line\nwith another line")
        #expect(chat.entries.isEmpty)
        check("  The control is enabled.  ")
        #expect(chat.entries.count == 1 && chat.entries.first?.status == nil)
        #expect(chat.entries.first?.outputSummary == "The control is enabled.")
    }

    @Test func liveProgressDoesNotEnterHistoryAndParallelFailureLeavesMainStepsCollapsed() async throws {
        let session = SkydivePresentation()
        let chat = session.chat
        chat.startArchive()
        session.phase = .understanding
        chat.commandID = UUID()
        session.transcribed("Inspect")
        session.associateSpeech("Inspect")
        session.showInference("Codex")
        let first = chat.begin("desktop_snapshot")
        let review = UUID()
        chat.parallel(.init(id: review, kind: .review, state: .started))
        let second = chat.begin("desktop_find")
        chat.end(first, status: "Observed")
        chat.end(second, status: "Found")
        session.thinking("Checking the selected item")
        let (window, host) = offscreenChat(session)
        defer { window.contentView = nil }
        let running = L10n.text("进行中", "Running")
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            shows(running, in: host) && shows("Checking the selected item", in: host)
        }
        #expect(shows(L10n.text("后台分析", "Background"), in: host))
        chat.parallel(.init(id: review, kind: .review, state: .failed, detail: "unknown", milliseconds: 72))
        session.responding("Checked")
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            shows("72 ms", in: host) && shows("Checked", in: host)
        }
        #expect(shows(L10n.text("画面证据不足", "Inconclusive preview"), in: host))
        #expect(!shows("desktop_snapshot", in: host) && !shows("desktop_find", in: host))
        #expect(!shows("Checking the selected item", in: host))
        chat.reply("Checked")
        let archive = chat.finishArchive()
        #expect(archive.map(\.kind) == ["user", "step", "parallel", "step", "assistant"])
        #expect(!archive.contains { $0.text.contains("Checking the selected item") })
        #expect(!window.isVisible)
    }

    @Test func historyShowsRecentParallelResultsWithTheirOriginalRequestAndExpandsEarlierOnes() async throws {
        let session = SkydivePresentation()
        let chat = session.chat
        chat.startArchive()
        session.phase = .codex
        chat.commandID = UUID()
        session.transcribed("First")
        session.associateSpeech("First")
        session.transcribed("Next")
        let analysis = UUID()
        chat.parallel(.init(id: analysis, kind: .recovery, state: .started, detail: "desktop_mouse_click"))
        chat.parallel(.init(id: analysis, kind: .recovery, state: .ready, milliseconds: 40))
        for name in ["Editor", "Viewer", "Browser"] {
            let id = UUID()
            chat.parallel(.init(id: id, kind: .surface, state: .started, detail: name))
            chat.parallel(.init(id: id, kind: .surface, state: .ready, milliseconds: 54))
        }
        let entries = chat.finishArchive().map(SkydiveLiveChat.Entry.init(record:))
        let view = SkydiveConversationRows(entries: entries).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 410), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let more = "skydive.chat.parallel.more"
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            shows("Browser", in: host) && accessibilityNode(more, in: host) != nil
        }
        #expect(!shows("Editor", in: host) && shows("Viewer", in: host))
        #expect(shows(L10n.text("先前指令「First」", "Earlier request “First”"), in: host))
        let button = try #require(accessibilityNode(more, in: host))
        try #require(button.accessibilityPerformPress?() == true)
        try await waitForLayout(in: host, timeout: .milliseconds(300)) { shows("Editor", in: host) }
        #expect(shows(L10n.text("相关工具 · desktop_mouse_click", "Related tool · desktop_mouse_click"), in: host))
        #expect(shows("Editor", in: host) && !window.isVisible)
    }

    @Test(arguments: [false, true])
    func earlierStepsAndRepliesShowTheirSourceAcrossCommands(sameTurn: Bool) async throws {
        let session = SkydivePresentation()
        session.phase = .codex
        let chat = session.chat
        chat.commandID = UUID()
        session.transcribed("First")
        session.associateSpeech("First")
        session.transcribed("Next")
        let step = chat.begin("desktop_find")
        chat.end(step, status: "Found")
        chat.responding("Done")
        let (window, host) = offscreenChat(session)
        defer { window.contentView = nil }
        let source = L10n.text("先前指令「First」", "Earlier request “First”")
        func sourceCount(in node: AnyObject) -> Int {
            let value: Any? = node.accessibilityValue?()
            if value as? String == source || node.accessibilityLabel?() == source { return 1 }
            return (node.accessibilityChildren?() ?? []).reduce(0) { $0 + sourceCount(in: $1 as AnyObject) }
        }
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { sourceCount(in: host) == 2 }
        #expect(sourceCount(in: host) == 2)
        if !sameTurn {
            chat.reply("Done")
            chat.commandID = UUID()
        }
        session.associateSpeech("Next")
        chat.reply("Next result")
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { shows("Next result", in: host) }
        #expect(sourceCount(in: host) == (sameTurn ? 0 : 2))
        let preceding = ["First", "Next", "desktop_find"]
        #expect(chat.entries.map(\.text) == preceding + (sameTurn ? [] : ["Done"]) + ["Next result"])
        #expect(!window.isVisible)
    }

    @Test func offscreenChatKeepsQueuedSpeechAndMarksUnconfirmedWords() async throws {
        let session = SkydivePresentation()
        session.phase = .codex
        let (window, host) = offscreenChat(session)
        defer { window.contentView = nil }
        session.transcribed("Queued")
        session.transcribing("Next draft")
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            shows("Queued", in: host) && shows("Next draft", in: host)
        }
        #expect(shows("Queued", in: host) && shows("Next draft", in: host))
        session.associateSpeech("Queued")
        session.phase = .listening
        session.speechMissed()
        session.transcribing("")
        session.speechMissed()
        let status = L10n.text("未确认，未执行", "Unconfirmed · Not executed")
        let notice = L10n.text("没听清，未执行。", "Didn’t catch that. Nothing ran.")
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            shows(status, in: host) && shows(notice, in: host)
        }
        #expect(shows(status, in: host) && shows(notice, in: host))
        #expect(shows("Next draft", in: host) && session.chat.entries.count == 3)
        #expect(!window.isVisible)
    }

    @Test func interruptionShowsTheReasonEvenBetweenToolsAndPreservesOnlyNewSpeech() throws {
        let reasons: [SkydivePresentation.Interruption] = [.control, .escape, .superseded, .vision]
        #expect(Set(reasons.map(\.message)).count == reasons.count)
        for reason in reasons {
            let session = SkydivePresentation()
            session.phase = .codex
            let chat = session.chat
            let step = chat.begin("desktop_snapshot")
            chat.end(step, status: "Observed", milliseconds: 16)
            session.transcribing("Next")
            session.interrupt(reason)
            let receipt = try #require(chat.entries.first)
            #expect(receipt.state == .completed && receipt.status == "Observed" && receipt.milliseconds == 16)
            #expect(chat.entries.filter { $0.kind == .notice }.map(\.text) == [reason.message])
            #expect(session.speaking == (reason == .superseded ? "Next" : nil))
            session.phase = .off
            session.interrupt(reason)
            #expect(chat.entries.isEmpty)
        }
    }

    @Test func offscreenInterruptionDistinguishesAPartialReplyFromTheReason() async throws {
        let session = SkydivePresentation()
        session.phase = .codex
        let (window, host) = offscreenChat(session)
        defer { window.contentView = nil }
        session.responding("The document is open")
        let pending = session.chat.begin("desktop_press")
        session.interrupt(.escape)
        session.chat.end(pending, status: "Late reply")
        session.phase = .listening
        let partial = L10n.text("回复未完成", "Partial reply")
        let reason = SkydivePresentation.Interruption.escape.message
        try await waitForLayout(in: host, timeout: .milliseconds(300)) {
            shows(partial, in: host) && shows(reason, in: host)
        }
        #expect(shows(partial, in: host) && shows(reason, in: host))
        #expect(shows("The document is open", in: host) && !shows("Late reply", in: host))
        #expect(session.chat.entries.map(\.state) == [.cancelled, .cancelled, .cancelled])
        #expect(!window.isVisible)
    }

    @Test func toolUpdatesAndCancellationAreScopedToTheirOwnRows() throws {
        let chat = SkydivePresentation().chat
        let success = chat.begin("desktop_find")
        let failure = chat.begin("Shell")
        let pending = chat.begin("desktop_snapshot")
        chat.end(failure, status: "Timed out", failed: true, milliseconds: 75)
        chat.end(success, status: "Found", milliseconds: 20)
        chat.responding("Partial answer")
        chat.transcribing("Discard me")
        chat.cancel()
        chat.end(pending, status: "Late event")
        chat.end(failure, status: "Second result")
        #expect(chat.entries.map(\.state) == [.completed, .failed, .cancelled, .cancelled])
        let first = try #require(chat.entries.first)
        #expect(first.status == "Found" && first.milliseconds == 20)
        let second = try #require(chat.entries.first { $0.id == failure })
        #expect(second.status == "Timed out" && second.milliseconds == 75)
        #expect(chat.entries.last?.text == "Partial answer")
        chat.reply("New reply")
        #expect(chat.entries.count == 5)
        chat.clear()
        chat.end(pending, status: "Stale")
        #expect(chat.entries.isEmpty)
    }

    @Test func longSessionsStayBoundedAndStoppingClearsLiveChat() {
        let session = SkydivePresentation()
        session.phase = .listening
        let task = session.chat.begin("Example")
        for index in 1...260 { session.chat.recognized("Test \(index)") }
        #expect(session.chat.entries.count <= 200 && session.chat.entries.first?.id == task)
        #expect(session.chat.entries.last?.text == "Test 260")
        session.chat.transcribing("Pending")
        session.chat.responding("Pending")
        session.phase = .off
        #expect(session.chat.entries.isEmpty)
        session.phase = .listening
        session.chat.recognized("New")
        session.chat.reply("Done")
        #expect(session.chat.entries.map(\.text) == ["New", "Done"])
    }

    @Test func newLinesFollowTheBottomUnlessReadingOlderMessages() {
        var follow = SkydiveChatFollow()
        let sameLine = follow.shouldScroll(atBottom: true, reading: false, heightChanged: false)
        let wrapped = follow.shouldScroll(atBottom: false, reading: false, heightChanged: true)
        let browsedBack = follow.shouldScroll(atBottom: false, reading: true, heightChanged: false)
        #expect(!sameLine && wrapped && !browsedBack)
        #expect(!follow.following)
        let reading = follow.shouldScroll(atBottom: false, reading: false, heightChanged: true)
        let reachedBottom = follow.shouldScroll(atBottom: true, reading: true, heightChanged: false)
        #expect(!reading && !reachedBottom)
        #expect(follow.following)
        let resumed = follow.shouldScroll(atBottom: false, reading: false, heightChanged: true)
        #expect(resumed)
    }

    @Test func stepsShowProgressAutomaticallyAndKeepManualDisclosureChoices() async throws {
        let chat = SkydivePresentation().chat
        let id = chat.begin("desktop_find")
        let second = chat.begin("desktop_snapshot")
        let view = SkydiveConversationSteps(steps: chat.entries).frame(width: 390)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 320), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func showsDetail() -> Bool {
            shows("desktop_find", in: host)
        }
        func toggle() throws {
            let disclosure = try #require(accessibilityNode("skydive.chat.steps.\(id)", in: host))
            try #require(disclosure.accessibilityPerformPress?() == true)
        }
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { showsDetail() }
        #expect(showsDetail())
        chat.end(id, status: "Found")
        chat.end(second, status: "Returned")
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { !showsDetail() }
        #expect(!showsDetail())
        try toggle()
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { showsDetail() }
        #expect(showsDetail())
        try toggle()
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { !showsDetail() }
        #expect(!showsDetail() && !window.isVisible)
    }

    @Test func receiptGroupsKeepStepOrderAndNeverReconstructRedactedArguments() throws {
        let args =
            #"{"commands_json":"[{\"command\":\"press\",\"args\":{\"key\":\"secret\"}},{\"command\":\"mouse-click\",\"args\":{\"xy\":[10,20]}}]","stop_on_error":true}"#
        let input = try #require(SkydiveToolArguments.preview(Data(args.utf8)))
        let groups = try #require(SkydiveReceiptFields(input)?.groups)
        #expect(groups.compactMap(\.title) == ["#1  press", "#2  mouse-click"])
        #expect(groups.map { $0.fields.map(\.value) } == [["true"], ["[redacted]"], ["[10,20]"]])
        let output = #"{"results":[[0,"press","delivered_verified"],[1,"mouse-click","not_delivered","STALE_REF"]]}"#
        let results = try #require(SkydiveReceiptFields(output)?.groups)
        #expect(results.compactMap(\.title) == groups.compactMap(\.title))
        #expect(results.last?.fields.map(\.value) == ["not_delivered", "STALE_REF"])
        #expect(SkydiveReceiptFields("truncated …") == nil)
    }

    @Test(arguments: [false, true])
    func toolDetailsFollowTheSelectedCallAndKeepItsFailureReason(hasArguments: Bool) async throws {
        let chat = SkydiveLiveChat()
        let args = #"{"ref_id":"e3"}"#
        let id = chat.begin("desktop_click", arguments: hasArguments ? args : nil)
        let other = chat.begin("desktop_mouse_click")
        chat.end(other, status: "Not executed", state: .notExecuted, diagnostic: "Other failure", milliseconds: 9)
        var selected: SkydiveLiveChat.Entry?
        let view = SkydiveConversationSteps(steps: chat.entries) { selected = $0 }.frame(width: 390)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 320), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let identifier = "skydive.chat.arguments.\(id)"
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            accessibilityNode(identifier, in: host) != nil
        }
        #expect(!shows(args, in: host) && !shows("Other failure", in: host))
        let button = try #require(accessibilityNode(identifier, in: host))
        try #require(button.accessibilityPerformPress?() == true)
        let entry = try #require(selected)
        #expect(entry === chat.entries.first)
        // Host the real sheet content offscreen. Opening an AppKit sheet would order a window on screen.
        let details = NSHostingView(
            rootView: SkydiveToolDetails(entry: entry).environment(\.accessibilityEnabled, true))
        window.setContentSize(.init(width: 590, height: 490))
        window.contentView = details
        let missing = L10n.text("这一步没有记录参数。", "No arguments were recorded for this step.")
        let running = L10n.text("进行中", "Running")
        let waiting = L10n.text("等待工具返回…", "Waiting for the tool…")
        try await waitForLayout(in: details, timeout: .milliseconds(200)) { shows(running, in: details) }
        #expect(shows("desktop_click", in: details) && shows(hasArguments ? "ref_id" : missing, in: details))
        if hasArguments {
            #expect(shows("e3", in: details))
        }
        #expect(shows(waiting, in: details))
        chat.end(
            id, status: "Failed", state: .failed, diagnostic: "Control changed", milliseconds: 21,
            outputSummary: "STALE_REF")
        try await waitForLayout(in: details, timeout: .milliseconds(200)) { shows("Control changed", in: details) }
        #expect(shows("Failed", in: details) && shows("21 ms", in: details))
        #expect(shows("STALE_REF", in: details) && !shows(waiting, in: details))
        #expect(shows(hasArguments ? "e3" : missing, in: details) && !shows("Other failure", in: details))
        // SwiftUI virtualizes controls in an offscreen scroll view. Exercise the
        // reusable receipt directly at its smallest width as well.
        if hasArguments {
            let receipt = NSHostingView(
                rootView: SkydiveToolReceipt(entry: entry).frame(width: 460).environment(\.accessibilityEnabled, true))
            window.contentView = receipt
            let sourceID = "skydive.chat.arguments.source"
            try await waitForLayout(in: receipt, timeout: .milliseconds(200)) {
                accessibilityNode(sourceID, in: receipt) != nil
            }
            let source = try #require(accessibilityNode(sourceID, in: receipt))
            try #require(source.accessibilityPerformPress?() == true)
            try await waitForLayout(in: receipt, timeout: .milliseconds(200)) { shows(args, in: receipt) }
            #expect(shows(args, in: receipt))
        }
        #expect(!window.isVisible)
    }

    @Test func offscreenChatAppearsWhenListeningAndKeepsItsOwnViewport() async throws {
        let session = SkydivePresentation()
        let view = SkydiveLiveChatView(session: session).frame(width: 390)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 340), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func shows(_ item: String) -> Bool { accessibilityNode("skydive.chat.\(item)", in: host) != nil }
        func frame(in node: AnyObject, matching matches: (AnyObject) -> Bool) -> NSRect? {
            if matches(node) { return node.accessibilityFrame?() }
            for child in node.accessibilityChildren?() ?? [] {
                if let found = frame(in: child as AnyObject, matching: matches) { return found }
            }
            return nil
        }
        func textFrame(_ text: String) -> NSRect? {
            frame(in: host) { node in
                let value: Any? = node.accessibilityValue?()
                return (value as? String) == text || node.accessibilityLabel?() == text
            }
        }
        session.phase = .preparing
        host.layoutSubtreeIfNeeded()
        #expect(!shows("empty"))
        session.phase = .listening
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { shows("empty") }
        #expect(shows("empty"))
        session.chat.transcribing("Test draft")
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { textFrame("Test draft") != nil }
        #expect(textFrame("Test draft") != nil && !shows("empty"))
        session.chat.recognized("Test request")
        session.phase = .acting
        let step = session.chat.begin("desktop_find")
        let second = session.chat.begin("desktop_snapshot")
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { textFrame("desktop_find") != nil }
        #expect(textFrame("desktop_find") != nil && textFrame("desktop_snapshot") != nil)
        session.chat.end(step, status: "Found", milliseconds: 42)
        session.chat.end(second, status: "Failed", failed: true, milliseconds: 24)
        session.chat.responding("Looking")
        session.chat.reply("Test answer")
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { textFrame("Test answer") != nil }
        for text in ["Test request", "desktop_find", "Found", "42 ms", "Failed", "Test answer"] {
            #expect(textFrame(text) != nil)
        }
        let request = try #require(textFrame("Test request"))
        let answer = try #require(textFrame("Test answer"))
        #expect(request.minX > answer.maxX)
        func viewport() -> NSRect? { frame(in: host) { $0.accessibilityRole?() == .scrollArea } }
        let initial = try #require(viewport())
        #expect(abs(initial.height - host.bounds.height) < 1)
        window.setContentSize(.init(width: 390, height: 560))
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { viewport()?.height == 560 }
        let resized = try #require(viewport())
        #expect(resized.height == 560)
        for i in 1...25 { session.chat.reply("Example \(i)") }
        func latestVisible() -> Bool {
            guard let last = textFrame("Example 25") else { return false }
            return resized.contains(last)
        }
        try await waitForLayout(in: host, timeout: .milliseconds(300)) { latestVisible() }
        #expect(latestVisible())
        #expect(viewport() == resized)
        session.phase = .off
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { viewport() == nil }
        #expect(viewport() == nil && session.chat.entries.isEmpty && !window.isVisible)
    }
}
