import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import Testing

@testable import OpenHootDesktop

@Suite
struct VoiceInputFenceTests {
    private func target(
        pid: pid_t = 41, window: UInt32 = 23, document: String = "first", focus: String = "field",
        editable: Bool = true, value: String? = nil, selection: Int? = nil
    ) -> VoiceInputFence.Target {
        .init(
            pid: pid, window: window, frame: .zero, document: document, title: "test",
            focus: focus, editable: editable, value: value,
            selection: selection.map { NSRange(location: 0, length: $0) })
    }

    @Test func changesMustStayInTheOriginalWindow() {
        let start = target()
        #expect(!start.accepts(start, typed: nil, changed: false))
        #expect(!start.accepts(target(pid: 42), typed: nil, changed: true))
        #expect(!start.accepts(target(window: 24), typed: nil, changed: true))
        #expect(start.accepts(target(focus: "other"), typed: nil, changed: false))
        #expect(start.accepts(target(document: "second"), typed: nil, changed: false))
        let field = target(value: "abc", selection: 0)
        #expect(field.accepts(target(value: "abc", selection: 3), typed: nil, changed: false))
    }

    @Test func directionalInputNeedsVisualFeedbackUnlessEditingText() throws {
        let left = try KeyChord("ArrowLeft")
        let scene = target(editable: false)
        #expect(!scene.accepts(scene, typed: nil, changed: true, key: left))
        let text = target(selection: 2)
        #expect(text.accepts(target(selection: 0), typed: nil, changed: false, key: left))
        #expect(!text.accepts(text, typed: nil, changed: true, key: left))
    }

    @Test func followingKeyRequiresExactTextInTheSameField() {
        let start = target()
        let text = "example"
        let result = target(value: text)
        #expect(start.accepts(result, typed: text, changed: false))
        #expect(!result.accepts(result, typed: text, changed: true))
        for other in [
            target(focus: "other", value: text), target(value: text + " extra"),
            target(document: "second", value: text), target(editable: false, value: text), target(),
        ] {
            #expect(!start.accepts(other, typed: text, changed: true))
        }
    }

    @MainActor
    @Test func fenceIsScopedToTheResponseAndRejectsNewGuidance() async throws {
        let fence = VoiceInputFence()
        let open = try #require(ConnectorLibrary.voiceTools.first { $0.name == "open" })
        let args = try open.arguments(["target": "Placeholder"])
        let elements = AppElements()
        #expect(VoiceInputFence.current == nil)
        try await VoiceInputFence.$current.withValue(fence) {
            #expect(VoiceInputFence.current === fence)
            // The first open has no previous window to inspect. These checks never launch an app.
            try await fence.begin("open", args: args, ticket: 6, elements: elements)
            do {
                try await fence.begin("open", args: args, ticket: 8, elements: elements)
                Issue.record("A new voice instruction must invalidate the previous commands.")
            } catch let interruption as ActInterruption {
                #expect(interruption == .guidance)
            }
        }
        #expect(VoiceInputFence.current == nil)
    }
}
