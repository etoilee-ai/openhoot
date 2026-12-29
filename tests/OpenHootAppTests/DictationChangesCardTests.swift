import AppKit
import SwiftUI
import Testing

@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// The card behind “6 changes · View”.
@Suite(.serialized) @MainActor
struct DictationChangesCardTests {
    private let spoken =
        "So, um, the first round went well. Four of the five people that we asked finished like without help. Uh, second, the finish page is too long."
    private let typed =
        "The first round went well. Four of the five people we asked finished without help. Second, the finish page is too long."

    @Test func marksCoverWordsAndNotTheSpacesAroundThem() {
        let text = DictationChanges(spoken: spoken, text: typed).marked
        for run in text.runs where run.strikethroughStyle != nil || run.underlineStyle != nil {
            let words = String(text[run.range].characters)
            #expect(words.first?.isWhitespace == false && words.last?.isWhitespace == false, "“\(words)”")
        }
        let struck = text.runs.filter { $0.strikethroughStyle != nil }.map { String(text[$0.range].characters) }
        #expect(struck.contains("that") && struck.contains("like"))
        let end = DictationChanges(spoken: "See you Monday", text: "See you Tuesday").marked
        #expect(String(end.characters) == "See you Monday Tuesday", "Two words are never run together")
        let chinese = DictationChanges(spoken: "我们周三开会", text: "我们周五开会").marked
        #expect(String(chinese.characters) == "我们周三五开会")
    }

    @Test func theTitleSaysWhatKindOfChangeItIs() async {
        await withInterface(in: .english) {
            #expect(DictationChanges(spoken: "the twelfth floor", text: "the 12th floor").title == "1 change")
            #expect(DictationChanges(spoken: "Yes go", text: "Yes, go").title == "Punctuation only")
            let rewrite = DictationChanges(spoken: "please move all of this", text: "a different sentence entirely")
            #expect(rewrite.title == "As spoken and polished" && rewrite.typed == "a different sentence entirely")
        }
    }

    private struct Paper: View {
        let cards: [DictationChangesCard]

        var body: some View {
            VStack(spacing: 20) {
                ForEach(cards.indices, id: \.self) { index in
                    cards[index].background(DictationBarColor.body, in: RoundedRectangle(cornerRadius: 4))
                }
            }
            .padding(20).frame(width: 480, alignment: .top)
            .background(Color(red: 0xcf / 255, green: 0xd3 / 255, blue: 0xdb / 255))
            .environment(\.colorScheme, .dark).environment(\.accessibilityEnabled, true)
        }
    }

    private func host(_ cards: [DictationChangesCard], height: CGFloat) -> (host: NSView, window: NSWindow) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: Paper(cards: cards).frame(height: height, alignment: .top))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 480, height: height), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        return (host, window)
    }

    private func card(
        _ changes: DictationChanges, spoken: String, restorable: Bool = true,
        actions: DictationBarController.Actions = .init(), close: @escaping () -> Void = {}
    ) -> DictationChangesCard {
        DictationChangesCard(changes: changes, spoken: spoken, restorable: restorable, actions: actions, close: close)
    }

    @Test func theWordsAsSpokenGoBackOnlyWhileTheFieldIsUntouched() async throws {
        var pressed: [String] = []
        let actions = DictationBarController.Actions(
            useAsSpoken: { pressed.append("use") },
            copyAsSpoken: {
                pressed.append("copy")
                return true
            })
        let changes = DictationChanges(spoken: spoken, text: typed)
        try await withInterface(in: .english) {
            for restorable in [true, false] {
                pressed = []
                let (host, window) = host(
                    [
                        card(changes, spoken: spoken, restorable: restorable, actions: actions) {
                            pressed.append("close")
                        }
                    ],
                    height: 260)
                defer { window.contentView = nil }
                @MainActor func node(_ id: String) throws -> AnyObject { try #require(accessibilityNode(id, in: host)) }
                try await waitForLayout(in: host) { accessibilityNode("dictation-copy-as-spoken", in: host) != nil }
                #expect(try node("dictation-use-as-spoken").isAccessibilityEnabled?() == restorable)
                _ = try node("dictation-use-as-spoken").accessibilityPerformPress?()
                _ = try node("dictation-copy-as-spoken").accessibilityPerformPress?()
                try await waitForLayout(in: host) {
                    accessibilityNode("dictation-copy-as-spoken", in: host)?.accessibilityLabel?() == "Copied"
                }
                _ = try node("dictation-close-changes").accessibilityPerformPress?()
                #expect(pressed == (restorable ? ["use", "copy", "close"] : ["copy", "close"]))
            }
        }
    }

    @Test(arguments: AppLanguage.allCases) func pictures(language: AppLanguage) async throws {
        let changes = DictationChanges(spoken: spoken, text: typed)
        let chinese = "嗯，晚饭我来订，呃，七点，不对，七点半，在公司楼下那家"
        let rewrite = DictationChanges(
            spoken: "please move all of this somewhere else", text: "A different sentence entirely, written again.")
        let long = String(repeating: spoken + " ", count: 8)
        try await withInterface(in: language) {
            let (host, window) = host(
                [
                    card(changes, spoken: spoken),
                    card(
                        DictationChanges(spoken: chinese, text: "晚饭我来订，七点半，在公司楼下那家。"), spoken: chinese,
                        restorable: false),
                    card(rewrite, spoken: "please move all of this somewhere else"),
                    card(
                        DictationChanges(spoken: long, text: String(repeating: typed + " ", count: 8)), spoken: long),
                ], height: 1_020)
            defer { window.contentView = nil }
            try renderPreview("overlay-changes-\(language == .chinese ? "zh" : "en")", in: host)
        }
    }

    @Test func aLongTextStopsAtTheTallestCard() {
        let long = String(repeating: spoken + " ", count: 12)
        let changes = DictationChanges(spoken: long, text: String(repeating: typed + " ", count: 12))
        let host = NSHostingView(rootView: card(changes, spoken: long).frame(maxHeight: 380))
        host.sizingOptions = [.maxSize, .intrinsicContentSize]
        host.setFrameSize(CGSize(width: 440, height: 380))
        host.layoutSubtreeIfNeeded()
        #expect(host.fittingSize.height <= DictationChangesCard.tallest + 1)
    }
}
