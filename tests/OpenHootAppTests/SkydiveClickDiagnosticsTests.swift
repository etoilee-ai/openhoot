import Foundation
import OpenHootContracts
import OpenHootInterface
import Testing

@testable import OpenHootPresentation

@MainActor
struct SkydiveClickDiagnosticsTests {
    @Test func frameAndScreenCoordinatesStayBoundToTheRequest() throws {
        let chat = SkydiveLiveChat()
        chat.startArchive()
        let turn = SkydiveLiveTurn(chat: chat)
        let args = Data(#"{"xy":"37,105","token":"secret-value"}"#.utf8)
        var action = SkydiveAction(target: "desktop_mouse_click", arguments: args)
        action.frameID = "0123456789af"
        turn.begin(action)
        let row = try #require(chat.entries.last)
        let nested = chat.begin("desktop_list_windows")
        turn.requestedClicks(action.target, arguments: Data(#"{"xy":"-512.75, 290.5","extra":"raw-wire"}"#.utf8))
        chat.end(nested, status: "Returned")
        turn.completeAction(.delivered("unverified"))
        #expect(row.state == .dispatched)
        #expect(row.requestedScreenPoints == "-512.75, 290.5")
        #expect(chat.entries.last?.requestedScreenPoints == nil)
        let data = try JSONEncoder().encode(chat.finishArchive())
        let text = String(decoding: data, as: UTF8.self)
        #expect(!text.contains("secret-value") && !text.contains("raw-wire"))
        let rows = try JSONDecoder().decode([SkydiveChatRecord.Row].self, from: data)
        let restored = SkydiveLiveChat.Entry(record: try #require(rows.first))
        #expect(restored.requestedScreenPoints == row.requestedScreenPoints)
        let preview = try #require(restored.arguments)
        let fields = try JSONDecoder().decode([String: String].self, from: Data(preview.utf8))
        #expect(fields["frame_id"] == action.frameID && fields["xy"] == "37,105")
    }

    @Test func rejectedAndRelativeClicksDoNotInventScreenPoints() {
        let chat = SkydiveLiveChat()
        let turn = SkydiveLiveTurn(chat: chat)
        let name = "desktop_mouse_click"
        var action = SkydiveAction(target: name, arguments: Data(#"{"xy":"5,7"}"#.utf8))
        action.frameID = "abcdef012345"
        turn.begin(action)
        turn.completeAction(.retryableObservation("stale"))
        turn.requestedClicks(name, arguments: Data(#"{"xy":"10,14"}"#.utf8))
        #expect(chat.entries.last?.arguments?.contains("abcdef012345") == true)
        for raw in [#"{"window_id":"w-2","window_xy":"12,20"}"#, #"{"xy":"2,nan"}"#, #"{"xy":"token,2"}"#] {
            turn.begin(name)
            turn.requestedClicks(name, arguments: Data(raw.utf8))
            turn.completeAction(.blocked("invalid"))
        }
        #expect(chat.entries.allSatisfy { $0.requestedScreenPoints == nil })
    }

    @Test func batchPreservesStepNumbersWithoutRecordingOtherInputs() throws {
        let chat = SkydiveLiveChat()
        let turn = SkydiveLiveTurn(chat: chat)
        turn.begin("desktop_batch")
        let batch = """
            [{"command":"mouse-click","args":{"xy":"10,20"}},
             {"command":"type","args":{"text":"unrelated"}},
             {"command":"mouse-click","args":{"xy":"25.5,-30"}}]
            """
        let wire = try JSONEncoder().encode(["commands_json": batch])
        turn.requestedClicks("desktop_batch", arguments: wire)
        #expect(chat.entries.last?.requestedScreenPoints == "#1  10.0, 20.0\n#3  25.5, -30.0")
    }
}
