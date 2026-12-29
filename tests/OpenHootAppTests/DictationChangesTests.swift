import Foundation
import Testing

@testable import OpenHootPresentation

/// History's Changes view compares the words as spoken with the text that was typed.
@Suite
struct DictationChangesTests {
    private func text(_ changes: DictationChanges, without kind: DictationChanges.Kind) -> String {
        changes.parts.filter { $0.kind != kind }.map(\.text).joined()
    }

    @Test(arguments: [
        ("um let us meet on Sunday no Monday", "Let us meet on Monday"),
        ("嗯，晚饭我来订，呃，七点", "晚饭我来订，七点"),
        ("Split this. Validate it", "Split this: validate it"),
        ("same text", "same text"), ("", "new"), ("gone", ""), (" lead", "  lead now "),
    ])
    func theTypedTextReadsBackExactly(spoken: String, text typed: String) {
        #expect(text(DictationChanges(spoken: spoken, text: typed), without: .removed) == typed)
    }

    @Test func aPhraseCountsOnceAndPunctuationNever() {
        #expect(DictationChanges(spoken: "the twelfth floor", text: "the 12th floor").count == 1)
        #expect(DictationChanges(spoken: "嗯，晚饭我来订，呃，七点", text: "晚饭我来订，七点").count == 2)
        #expect(DictationChanges(spoken: "open hood is here", text: "OpenHoot is here").count == 1)
        let days = DictationChanges(spoken: "我们周三开会", text: "我们周五开会")
        #expect(days.parts == [.init(.same, "我们周"), .init(.removed, "三"), .init(.added, "五"), .init(.same, "开会")])
        let marks = DictationChanges(spoken: "Yes. Go", text: "Yes, go")
        #expect(marks.count == 1 && marks.changed)
        let comma = DictationChanges(spoken: "Yes go", text: "Yes, go")
        #expect(comma.count == 0 && comma.changed)
    }

    @Test func spacingAndTheStyleOfAMarkAreNoChange() {
        #expect(!DictationChanges(spoken: "用OpenHoot开会。", text: "用 OpenHoot 开会.").changed)
        #expect(!DictationChanges(spoken: "“go”", text: "\"go\"").changed)
        #expect(DictationChanges(spoken: "slack", text: "Slack").count == 1, "Case is a change")
    }

    @Test func anApostropheBelongsToItsWord() {
        let changes = DictationChanges(spoken: "um, let's go", text: "Let’s go")
        #expect(changes.parts == [.init(.removed, "um, let's "), .init(.added, "Let’s "), .init(.same, "go")])
        #expect(!DictationChanges(spoken: "it's fine", text: "it’s fine").changed)
        let quoted = DictationChanges(spoken: "用‘Slack’说", text: "用‘Slack’讲")
        #expect(quoted.parts == [.init(.same, "用‘Slack’"), .init(.removed, "说"), .init(.added, "讲")])
    }

    @Test func aRewriteIsNotDrawnInsideTheLine() {
        #expect(DictationChanges(spoken: "please move all of this", text: "a different sentence entirely").rewritten)
        #expect(!DictationChanges(spoken: "please move all of this", text: "please move this").rewritten)
    }

    @Test func aLongDictationIsComparedQuickly() {
        let spoken = (0..<3_000).map { "word\($0 % 97)" }.joined(separator: " ")
        let typed = (0..<3_000).map { $0 % 50 == 0 ? "changed" : "word\($0 % 97)" }.joined(separator: " ")
        #expect(DictationChanges(spoken: spoken, text: typed).count >= 1)
    }

    @Test func aRemovalIsDrawnAfterTheWordItFollowed() {
        let changes = DictationChanges(spoken: "to, uh, Sunday, no, Monday", text: "to Monday")
        #expect(
            changes.drawn == [
                .init(.same, "to"), .init(.removed, ", uh, Sunday, no,"), .init(.same, " "), .init(.same, "Monday"),
            ])
        #expect(changes.drawn.filter { $0.kind != .removed }.map(\.text).joined() == "to Monday")
        let days = DictationChanges(spoken: "我们周三开会", text: "我们周五开会")
        #expect(days.drawn == days.parts)
    }
}
