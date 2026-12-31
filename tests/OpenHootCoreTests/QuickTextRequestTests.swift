import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import OpenHootIntelligence
import OpenHootPorts
import XCTest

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
                    respond: { _ in
                        calls.append("general")
                        return LocalModelReply(text: #"{"updates":[]}"#)
                    })
            })
        detector.reset()
        let polish = request("润色一下：我们我们明天见。")
        XCTAssertTrue(detector.canFinishText(polish))
        XCTAssertFalse(detector.canFinishText(request("润色一下：我们明天见")))
        XCTAssertFalse(detector.canFinishText(request("翻译成英文：我今天想去但是。")))
        let update = try await detector.detect(messages: [polish], automaticRecovery: false)
        XCTAssertEqual(update.first?.text, "我们明天见。")
        XCTAssertTrue(detector.textOnly)
        XCTAssertEqual(calls, ["我们我们明天见。"])
        detector.reset()
        let translation = request("翻译成英文。", selection: "来开会吧。")
        let changes = try await detector.detect(messages: [translation], automaticRecovery: false)
        XCTAssertTrue(changes.isEmpty)
        XCTAssertFalse(detector.textOnly)
        XCTAssertEqual(calls, ["我们我们明天见。", "unavailable", "general"])
    }

    func testNamedTranslationsSeparateTheSourceFromTheCommand() throws {
        for words in [
            "帮我翻译成英文，我明天下午到", "我明天下午到，帮我翻译成英文。", "帮我把我明天下午到翻译成英文",
            "帮我翻译成英文我明天下午到", "我明天下午到帮我翻译成英文。",
            "帮我把这句话翻成英文：我明天下午到", "帮我翻成英语，我明天下午到",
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
