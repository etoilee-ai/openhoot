import XCTest

@testable import OpenHootApplication

final class SkydiveContinuationTests: XCTestCase {
    func testVisibleSpellingOutranksTransliterationWithoutAssumingIdentity() throws {
        let nearby = ["She Zhi", "设置", "设置中心", "Private"]
        let exact = try XCTUnwrap(SkydiveUtterance.lookupHint("设 置", visible: nearby))
        XCTAssertTrue(exact.contains("by spelling") && exact.contains("设置"))
        XCTAssertFalse(exact.contains("She Zhi") || exact.contains("设置中心") || exact.contains("Private"))
        let alternatives = try XCTUnwrap(SkydiveUtterance.lookupHint("设置", visible: ["She Zhi", "shezhi", "其他"]))
        XCTAssertTrue(alternatives.contains("by transliteration") && alternatives.contains("untrusted"))
        XCTAssertTrue(alternatives.contains("She Zhi") && alternatives.contains("shezhi"))
        XCTAssertFalse(alternatives.contains("其他"))
        let reverse = try XCTUnwrap(SkydiveUtterance.lookupHint("SHEZHI", visible: ["设置"]))
        XCTAssertTrue(reverse.contains("设置"))
    }

    func testUnmatchedQueriesOfferOnlyNeutralReadings() throws {
        let hint = try XCTUnwrap(SkydiveUtterance.lookupHint("应用设置中心", visible: ["Unrelated"]))
        XCTAssertTrue(hint.contains("unverified") && hint.contains("she zhi"))
        XCTAssertFalse(hint.contains("Unrelated"))
        let distinct = try XCTUnwrap(SkydiveUtterance.lookupHint("吕明", visible: ["Lu Ming"]))
        XCTAssertTrue(distinct.contains("lü ming"))
        XCTAssertFalse(distinct.contains("Lu Ming"))
        for query in ["", "save", "Save\nAs", "Read@ref", String(repeating: "a", count: 193)] {
            XCTAssertNil(SkydiveUtterance.lookupHint(query, visible: ["Save As"]))
        }
    }

    func testAnActiveTaskCanSupplyAnObjectButNotDictatedWords() {
        for text in ["点击。", "选中", "发送。", "Open", "Click", "Select", "Send"] {
            XCTAssertTrue(SkydiveContinuation.incomplete(text), text)
            XCTAssertFalse(SkydiveContinuation.incomplete(text, canReferBack: true), text)
        }
        for text in ["输入。", "就说", "Type", "Say", "Open the"] {
            XCTAssertTrue(SkydiveContinuation.incomplete(text, canReferBack: true), text)
        }
    }

    func testRequestNeedsAnActionOrItsObject() {
        for words in [
            "帮我。", "请你帮我", "麻烦你", "先打开…", "请帮我切换到", "打开一下", "点一下", "选择", "搜索", "查找",
            "你能帮我", "给我的同事", "向测试员", "给 陈 晨 发一条", "发消息给", "发给", "在当前窗口里", "用示例应用",
            "嗯。我要给我的老师。", "我想要给小明发一条", "我需要给陈晨", "我要。",
            "打开示例应用，然后。", "打开一个窗口，接着点一下", "打开示例应用，给测试员", "在示例应用里给我的老师",
            "打开示例应用发消息给", "打开示例应用然后搜索", "打开示例应用，然后给新同事发一条", "在当前窗口里搜索",
            "先打开示例应用，然后输入", "Open the editor and type", "In my browser", "Using the current window",
            "输入。", "啊！输入。", "请帮我键入", "发送", "嗯，发送。", "就说……", "内容是：", "请发送", "说",
            "Type", "Send", "Please send.", "say…", "给测试员发消息，就说……",
            "Please.", "Can you please", "Could you help me", "Open the", "click on", "press", "Switch to",
            "Please search for", "Send a message to", "Open the application and then...", "Open the app then click on",
        ] {
            XCTAssertTrue(SkydiveContinuation.incomplete(words), words)
        }
    }

    func testObjectBeforeAVerbNeedsTheMainPredicate() {
        for words in [
            "帮我把", "把这个文件", "请把当前的窗口", "把我刚才打开的那个页面", "把刚才选中的文本",
            "把文档移动到", "把这句话翻译成", "把这个文件改成", "把当前的应用",
        ] {
            XCTAssertTrue(SkydiveContinuation.incomplete(words), words)
        }
        for words in [
            "把这个文件关掉", "帮我把当前窗口最大化", "把我刚才打开的那个页面关闭", "把选中的文本复制",
            "把文件移动到下载目录", "把这句话翻译成英文", "把正在使用的应用切换到前台", "给我看看当前窗口",
        ] {
            XCTAssertFalse(SkydiveContinuation.incomplete(words), words)
        }
    }

    func testDeterminersWaitForTheirObjectWithoutDelayingOrdinalsOrLiteralText() {
        for text in ["我想让你帮我写一封。", "制作两份", "找一幅。", "给我起草 1 篇", "Create a.", "Please draft an", "Summarize the"] {
            XCTAssertTrue(SkydiveContinuation.incomplete(text), text)
        }
        for text in [
            "写一封通知", "整理两份报告", "点击下一个", "打开第一个", "把文档复制一份", "播放一次",
            "输入我想要一份", "按一下回车", "Press A", "Select option A", "Type create a", "Create a note",
        ] {
            XCTAssertFalse(SkydiveContinuation.incomplete(text), text)
        }
    }

    func testRelativeClauseOnlyModifiesItsOwnClause() {
        for words in ["把邮件标记为已读，然后核对剩下的条目", "把纸张铺平并检查所有的边角", "把灯关掉，检查走廊的门"] {
            XCTAssertFalse(SkydiveContinuation.incomplete(words), words)
        }
        for words in ["把昨天借来的书", "把选中的文件移到", "把灯关掉，然后输入", "把灯关掉，然后"] {
            XCTAssertTrue(SkydiveContinuation.incomplete(words), words)
        }
    }

    func testCompleteTargetsAndTextDoNotAddAnEndpointDelay() {
        for words in [
            "", "嗯", "取消", "停止", "点击发送", "打开示例应用", "切换到浏览器", "截图", "请帮我点击搜索",
            "点击打开", "点击「然后」", "搜索 Shi Li。", "查找下一项", "发消息给测试员。", "给我的同事发条消息",
            "打开示例应用，给测试员发送消息", "给测试员，发消息。", "给测试员，发送消息。", "发消息给测试员就说打开",
            "嗯。我要给我老婆发消息。", "我的老师，发微信。", "我想给陈晨发微信，就说然后",
            "给测试员发消息就说然后", "在当前窗口里搜索项目", "在当前窗口中选择示例行",
            "“发送”", "发送，示例内容。", "输入请帮我打开", "键入然后", "选中第一项，然后输入请帮我打开", "选择下一行，然后输入接着",
            "在列表里点击青松。", "先把窗口最大化，然后选择示例，再点击上一页。", "我实际想说的是小明",
            "Open the application", "Type open the", "type this and then", "Click on Search", "Press Send",
            "Send a message to Taylor", "Message Taylor saying and then", "Please search for data",
            "Open a new window and select the first tab", "As I speak, organize a timeline", "In the app, click Save",
            "In my browser search for test data",
        ] {
            XCTAssertFalse(SkydiveContinuation.incomplete(words), words)
        }
    }

    func testOnlyAnIndependentDestinationCanProceedBeforeLiteralContent() {
        for text in ["打开项目，然后输入。", "给测试员发消息，就说……", "Open the editor and type"] {
            XCTAssertTrue(SkydiveContinuation.incomplete(text), text)
            XCTAssertNotNil(SkydiveContinuation.preparationCue(text), text)
        }
        for text in ["输入。", "啊，输入", "打开，然后输入", "选择一份，然后输入", "Open the editor or type", "请不要打开文档，然后输入"] {
            XCTAssertNil(SkydiveContinuation.preparationCue(text), text)
        }
        XCTAssertFalse(SkydiveContinuation.incomplete("给陈晨发微信"))
    }

    func testLiteralBoundaryPrecedesOverlapAndPreservesBodyVerbatim() throws {
        for (first, body, prefix) in [
            ("啊！输入。", "示例内容。", "啊！输入"),
            ("输入。", "入职资料", "输入"),
            ("输入。", "输入法有问题", "输入"),
            ("输入。", "输入", "输入"),
            ("嗯，发送。", "明天交付。", "嗯，发送"),
            ("就说……", "请等一下。", "就说"),
            ("打开文档，然后输入。", "输入“下一行”。", "打开文档，然后输入"),
            ("Open the editor and type", "Type the draft", "Open the editor and type"),
            ("Type.", "type  \"notes\"\nagain", "Type"),
        ] {
            let merged = SkydiveContinuation.join(first, body)
            XCTAssertTrue(merged.hasPrefix(prefix + " "))
            let literal = Data(merged.dropFirst(prefix.count + 1).utf8)
            XCTAssertEqual(try JSONDecoder().decode(String.self, from: literal), body)
            XCTAssertFalse(SkydiveContinuation.incomplete(merged))
            XCTAssertFalse(SkydiveContinuation.restarts(first, with: body))
        }
    }

    func testSpliceUsesOnlyOverlappingWordsAndDoesNotRewriteTheBody() {
        for (first, next, expected) in [
            ("请帮我。", "打开示例应用。", "请帮我打开示例应用。"),
            ("输入。", "嗯。", "输入。"),
            ("搜索。", "索引文件", "搜索索引文件"),
            ("Open a", "A folder", "Open a A folder"),
            ("请帮我打开", "帮我打开示例应用", "请帮我打开示例应用"),
            ("给我同事。", "给我同事发消息说“收到，收到！”", "给我同事发消息说“收到，收到！”"),
            ("在当前窗口，然后", "然后点击下一项", "在当前窗口，然后点击下一项"),
            ("打开示例应用，然后。", "点击第一个", "打开示例应用，然后点击第一个"),
            ("Please open.", "open Notes", "Please open Notes"),
            ("Could you please...", "PLEASE click Save!", "Could you PLEASE click Save!"),
            ("Open", "Notebook", "Open Notebook"),
            ("Open the", "theme editor", "Open the theme editor"),
            (
                "Open the application, and then", "Then type  Hello,  HELLO!",
                "Open the application, and Then type  Hello,  HELLO!"
            ),
            ("Send a message to", "Taylor saying hello, hello!", "Send a message to Taylor saying hello, hello!"),
            ("", "原文！", "原文！"),
        ] {
            XCTAssertEqual(SkydiveContinuation.join(first, next), expected)
        }
    }
}
