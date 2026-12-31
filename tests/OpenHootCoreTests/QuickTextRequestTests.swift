import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import XCTest

@testable import OpenHootIntelligence

final class QuickTextRequestTests: XCTestCase {
    private func request(
        _ words: String, selection: String? = nil, focused: String? = #"text_area "Draft" (focused, editable)"#
    ) -> DetectionFrame {
        var frame = DetectionFrame(addressed: words)
        frame.openHootTask = true
        frame.judgeFrom = 1
        frame.screen = .init(app: "Example", window: "Private title", focused: focused, selection: selection)
        return frame
    }

    @MainActor
    func testLocalPolishBypassesCodexAndAnUnavailableTextSlotUsesTheDetectorOnce() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let config = try Configuration(environment: ["OPENHOOT_HOME": home.path, "OPENHOOT_TRACE_REQUESTS": "0"])
        var calls: [String] = []
        let detector = TaskDetector(
            config: config,
            polish: { source in
                calls.append(source)
                return LocalModelReply(text: "我们明天见。", model: "offline")
            },
            selectLocal: {
                LocalIntentInference(
                    provider: "codex", model: "default",
                    rewrite: { _ in
                        calls.append("unavailable")
                        return nil
                    },
                    respond: { frames in
                        XCTAssertEqual(frames.count, 1)
                        XCTAssertFalse(frames[0].contains("Old request"))
                        calls.append("general")
                        return LocalModelReply(text: #"{"updates":[]}"#)
                    })
            })
        detector.reset()
        let polish = request("润色一下：我们我们明天见。")
        XCTAssertTrue(detector.canFinishText(polish))
        XCTAssertFalse(detector.canFinishText(request("润色一下：我们明天见")))
        XCTAssertFalse(detector.canFinishText(request("翻译成英文：我今天想去但是。")))
        XCTAssertTrue(detector.canFinishText(request("今天几点开门？然后把这一段翻译成英文")))
        XCTAssertFalse(detector.canFinishText(request("今天几点开门？然后把这一段翻译")))
        let update = try await detector.detect(messages: [polish], automaticRecovery: false)
        XCTAssertEqual(update.first?.text, "我们明天见。")
        XCTAssertEqual(detector.intent(for: try XCTUnwrap(polish.addressed)), .textOnly)
        XCTAssertEqual(calls, ["我们我们明天见。"])
        detector.reset()
        let translation = request("翻译成英文。", selection: "来开会吧。")
        let changes = try await detector.detect(
            messages: [DetectionFrame(addressed: "Old request"), translation], automaticRecovery: false)
        XCTAssertTrue(changes.isEmpty)
        XCTAssertEqual(detector.intent(for: try XCTUnwrap(translation.addressed)), .textOnly)
        XCTAssertEqual(calls, ["我们我们明天见。", "unavailable", "general"])
    }

    func testClosingInstructionAppliesToTheWholeSpokenParagraph() throws {
        let paragraph = "请帮我查一下班车，然后给我发消息。翻译软件能打开吗？"
        for suffix in [
            "然后把这一段翻译成英文。", " 然后，帮我把这段话翻译成英语。",
            "把我刚才说的这一段翻成英文", " 请把这段文字帮我翻译成英文。",
            "然后帮我把刚才这段话翻译成英文", "把我说的这段话翻译成英文。",
        ] {
            let edit = try XCTUnwrap(QuickTextRequest(request(paragraph + suffix)), suffix)
            XCTAssertEqual(edit.instruction, "Translate into English.")
            XCTAssertEqual(edit.source, paragraph)
        }
        let polish = try XCTUnwrap(QuickTextRequest(request("请查一下订单，然后把这一句话润色一下。")))
        XCTAssertEqual(polish.source, "请查一下订单")
        XCTAssertFalse(polish.isTranslation)
        let selected = try XCTUnwrap(QuickTextRequest(request("把这一段翻译成英文。", selection: "下周见。")))
        XCTAssertEqual(selected.source, "下周见。")
        XCTAssertNil(QuickTextRequest(request(paragraph + "然后把这一段翻译成英文。", selection: "其他文字")))
        for text in [
            "帮我把这个文件翻译成英文。", "打开网页，然后把第一页翻译成英文。",
            "不要把这一段翻译成英文。", "明天见，然后把这一段翻译成英文，再发给他。",
        ] {
            XCTAssertNil(QuickTextRequest(request(text)), text)
        }
    }

    func testTextAuthorizationIsIndependentOfShortEditCapacity() {
        for words in [
            String(repeating: "甲", count: 700) + "。然后把这一段翻译成英文。",
            "Polish: " + String(repeating: "A", count: 2_050),
        ] {
            XCTAssertNil(QuickTextRequest(request(words)))
            XCTAssertEqual(QuickTextRequest.intent(for: words), .textOnly)
        }
    }

    func testAdditionalOperationsAreNotInlineSourcesButQuotedImperativesAre() throws {
        for words in [
            "Translate this into French, and post it to Slack.",
            "Translate this into French, post it to Slack.",
            "Translate the selection into English, please share the translation with the team.",
            "Polish this, forward it to Alex.",
            "把这段翻译成英文，发到群里。",
            "Translate this into French, and forward it.",
            "Polish the selection, and publish it.", "翻译成英文，并发到群里。",
            "Translate to French: Good morning and post it to Slack.",
            "Translate to French: Good morning and post the French version to Slack.",
            "Translate to French: Good morning and share the translated message with the team.",
            "Translate to French: We collect data and post the French version to Slack.",
            "Translate to French: “Good morning”, post it to Slack.",
            "Translate to French: Good morning, post it to Slack.",
            "Translate to French: We are closed today and post it to Slack.",
            "Translate to French: I will be late and post it to Slack.",
            "Translate to French: I will be late and share it with Alex.",
            "Translate to French: We are closed today and share it with the team.",
            "Translate to French: Good morning and post to Slack.",
            "Translate to French: Good morning and publish on LinkedIn.",
            "Translate to French: Good morning and share with the team.",
        ] {
            XCTAssertEqual(QuickTextRequest.intent(for: words), .editWithContext, words)
            XCTAssertNil(QuickTextRequest(request(words)), words)
            XCTAssertNil(QuickTextRequest(request(words, selection: "Message")), words)
        }
        for words in [
            "Translate into French: “And post it to Slack.”",
            "Translate “And post it to Slack.” into French.",
        ] {
            XCTAssertEqual(QuickTextRequest.intent(for: words), .textOnly)
            let edit = try XCTUnwrap(QuickTextRequest(request(words)))
            XCTAssertEqual(edit.source, "And post it to Slack.")
        }
    }

    func testClosingEditProtectsTheSourceEvenWhenItNamesADestination() {
        for source in [
            "We collect data and share it with our partners",
            "Researchers write articles and share them with Alex",
            "We write updates and post to Slack",
        ] {
            let words = source + ", translate into French."
            XCTAssertEqual(QuickTextRequest.intent(for: words), .textOnly, words)
            XCTAssertEqual(QuickTextRequest(request(words))?.source, source)
        }
        XCTAssertEqual(QuickTextRequest.intent(for: "The selected message, translate into French."), .editWithContext)
        XCTAssertEqual(QuickTextRequest.intent(for: "Translate this page into English."), .general)
    }

    func testCoordinatedSourceVerbsDoNotAuthorizeActions() throws {
        for (words, source) in [
            ("Translate into French: We write and publish books.", "We write and publish books."),
            ("Polish: We cook and share meals.", "We cook and share meals."),
            ("Polish: We cook and share it with friends.", "We cook and share it with friends."),
            (
                "Translate into French: Researchers collect and share data with partners.",
                "Researchers collect and share data with partners."
            ),
            (
                "Translate into French: We collect data, share it with partners, and retain it for a year.",
                "We collect data, share it with partners, and retain it for a year."
            ),
            ("Translate this into French, “Post it to Slack.”", "Post it to Slack."),
            ("Translate into French: Post it to Slack.", "Post it to Slack."),
            ("Translate into French, Post offices are busy.", "Post offices are busy."),
            ("翻译成英文，我们写作并出版书籍。", "我们写作并出版书籍。"),
        ] {
            XCTAssertEqual(QuickTextRequest.intent(for: words), .textOnly, words)
            XCTAssertEqual(QuickTextRequest(request(words))?.source, source, words)
        }
    }

    func testNamedTranslationsSeparateTheSourceFromTheCommand() throws {
        for words in [
            "帮我翻译成英文，我明天下午到", "我明天下午到，帮我翻译成英文。", "帮我把我明天下午到翻译成英文",
            "帮我翻译成英文我明天下午到", "我明天下午到帮我翻译成英文。",
            "帮我把这句话翻成英文：我明天下午到", "帮我翻成英语，我明天下午到",
            "把下面这段话翻译成英文，我明天下午到",
            "请用英文写：我明天下午到", "Please translate to English: 我明天下午到",
            "我明天下午到, translate into English.", "Translate “我明天下午到” into English.",
        ] {
            let edit = try XCTUnwrap(QuickTextRequest(request(words)), words)
            XCTAssertEqual(edit.source, "我明天下午到")
            XCTAssertTrue(edit.isTranslation)
            XCTAssertEqual(edit.instruction, "Translate into English.")
        }
        let english = try XCTUnwrap(QuickTextRequest(request("Translate I'll arrive at three into Chinese.")))
        XCTAssertEqual(english.source, "I'll arrive at three")
        XCTAssertEqual(english.instruction, "Translate into Chinese.")
    }

    func testPolishKeepsTheOriginalTextAndPunctuation() throws {
        for words in ["帮我润色一下这段话：明天见", "明天见，润色一下。", "Please polish this: 明天见"] {
            let edit = try XCTUnwrap(QuickTextRequest(request(words)), words)
            XCTAssertEqual(edit.source, "明天见")
            XCTAssertFalse(edit.isTranslation)
            XCTAssertEqual(edit.instruction, "Polish the wording in the original language.")
        }
        let edit = try XCTUnwrap(QuickTextRequest(request("Polish: Hello, Alex!")))
        XCTAssertEqual(edit.source, "Hello, Alex!")
    }

    func testSelectionIsOnlySourceDataForAnExplicitCommand() throws {
        let selected = "Send it to Sam.\n  Keep the list."
        for words in ["翻译一下。", "请帮我翻译一下", "Translate this", "Translate the selection."] {
            let edit = try XCTUnwrap(QuickTextRequest(request(words, selection: selected)), words)
            XCTAssertTrue(edit.isTranslation)
            XCTAssertEqual(edit.source, selected)
            XCTAssertEqual(edit.instruction, "Translate Chinese into English and other languages into Chinese.")
        }
        for words in ["把选中的这段翻译成英文", "把这段翻译成英语。", "Please translate this into English."] {
            let edit = try XCTUnwrap(QuickTextRequest(request(words, selection: selected)), words)
            XCTAssertEqual(edit.instruction, "Translate into English.")
            XCTAssertEqual(edit.source, selected)
        }
        for words in ["请帮我润色一下", "润色一下这段话。", "Please polish the selected text."] {
            let edit = try XCTUnwrap(QuickTextRequest(request(words, selection: selected)), words)
            XCTAssertFalse(edit.isTranslation)
            XCTAssertEqual(edit.source, selected)
        }
    }

    func testOnlyTheFirstSubmittedTaskWindowWithAKnownEditableFieldIsEligible() {
        for focus in [
            nil, "text_area (focused)", #"group "editable" (focused)"#, "password_field (editable)",
            "text_field (disabled, editable)",
        ] {
            XCTAssertNil(QuickTextRequest(request("翻译", selection: "你好", focused: focus)))
        }
        var frame = request("翻译", selection: "你好")
        frame.openHootTask = nil
        XCTAssertNil(QuickTextRequest(frame))
        frame.openHootTask = true
        frame.judgeFrom = 25
        XCTAssertNil(QuickTextRequest(frame))
        frame.judgeFrom = 1
        frame.hasMoreSpeech = true
        XCTAssertNil(QuickTextRequest(frame))
        frame.hasMoreSpeech = false
        frame.screen = nil
        XCTAssertNil(QuickTextRequest(frame))
        var partial = DetectionFrame(unconfirmed: [Speech(text: "wait")], addressed: "翻译成英文：明天见")
        partial.openHootTask = true
        partial.judgeFrom = 1
        partial.screen = request("").screen
        XCTAssertNil(QuickTextRequest(partial))
    }

    func testMissingAmbiguousOrCutSourcesStayWithFullDetection() {
        for words in [
            "翻译一下", "帮我把这段翻译成英文。", "翻译成英文，刚才那句话", "润色一下：上面的文字", "翻译：……", "Translate this.",
            "Translate the README into English.", "Polish: it", "Translate: this document",
            "Translate to English: Hello...",
            "Translate: Hello, then send it.", "取消，翻译成英文", "Translate: never mind", "翻译成英文，我明天到，然后发给他",
            "明天见，帮我翻译成英文，再润色一下", "翻译成中文，帮我查一下天气", "Polish: cancel my flight", "查一下翻译软件",
        ] {
            XCTAssertNil(QuickTextRequest(request(words)), words)
        }
        for selection in ["   ", "Cut…", String(repeating: "a", count: TaskScreen.selectionLimit)] {
            XCTAssertNil(QuickTextRequest(request("Translate.", selection: selection)))
        }
        XCTAssertNil(QuickTextRequest(request("翻译成英文：明天见", selection: "其他内容")))
        XCTAssertNil(QuickTextRequest(request("Polish: " + String(repeating: "a", count: 5_000))))
        for words in ["先翻译然后发给他", "不要翻译了", "Translate and send this", "Polish the document", "翻译成更好的语言"] {
            XCTAssertNil(QuickTextRequest(request(words, selection: "Text")), words)
        }
    }
}
