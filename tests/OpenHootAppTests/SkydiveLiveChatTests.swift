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

    @Test func onlyAdoptedControlsShowAPrefetchedRead() {
        let chat = SkydiveLiveChat()
        let live = SkydiveLiveTurn(chat: chat)
        live.observedApp("Example", preparedControls: true)
        #expect(chat.entries.map(\.text) == ["desktop_context", "desktop_snapshot"])
        #expect(chat.entries.last?.status == L10n.text("已预读", "Prefetched"))
        #expect(SkydiveConversationSteps(steps: chat.entries).state == .observed)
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

    @Test func aRejectedToolDisclosesItsOwnReasonInAnExpandedGroup() async throws {
        let chat = SkydiveLiveChat()
        let live = SkydiveLiveTurn(chat: chat)
        live.begin("desktop_click")
        live.completeAction(.retryableObservation("STALE_REF private"))
        live.begin("desktop_mouse_click")
        live.completeAction(.retryableObservation("TARGET_OCCLUDED private"))
        let view = SkydiveConversationSteps(steps: chat.entries).frame(width: 390)
            .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 390, height: 320), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        let id = chat.entries[0].id
        func showsReason(_ index: Int) -> Bool {
            // Selectable text exposes its rendered value without a SwiftUI identifier on macOS.
            guard let expected = chat.entries[index].diagnostic else { return false }
            func visible(in node: AnyObject) -> Bool {
                let value: Any? = node.accessibilityValue?()
                if value as? String == expected || node.accessibilityLabel?() == expected { return true }
                return (node.accessibilityChildren?() ?? []).contains { visible(in: $0 as AnyObject) }
            }
            return visible(in: host)
        }
        func toggle() throws {
            let disclosure = try #require(accessibilityNode("skydive.chat.reason.\(id)", in: host))
            try #require(disclosure.accessibilityPerformPress?() == true)
        }
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            accessibilityNode("skydive.chat.reason.\(id)", in: host) != nil
        }
        #expect(!showsReason(0) && !showsReason(1))
        try toggle()
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { showsReason(0) }
        #expect(showsReason(0) && !showsReason(1))
        try toggle()
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { !showsReason(0) }
        #expect(!showsReason(0) && !window.isVisible)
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
