import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import Testing

@testable import OpenHootExecution

@Suite @MainActor
struct VoicePlanTests {
    @Test func longPlansAndRepeatedUpdatesKeepTheSameRevisionAndRejectReplays() {
        let plan = VoicePlan()
        plan.advance(to: 1)
        for index in 0..<4100 {
            guard plan.replace([], base: index, input: 1, updateID: "id-\(index)") == .accepted else {
                Issue.record("Plan unexpectedly stopped accepting changes")
                return
            }
        }
        let list = Array(repeating: VoicePlanStep(step: "Read", status: .pending), count: 65)
        #expect(plan.replace(list, base: 4100, input: 1, updateID: "more") == .accepted)
        #expect(plan.steps == list)
        #expect(plan.replace([], base: 4101, input: 1, updateID: "id-0") == .duplicate)
    }

    @Test func revisionsRejectStaleEditsAndReplaysDoNotRunTwice() {
        let plan = VoicePlan()
        var published = 0
        plan.onChange = { published += 1 }
        let item = VoicePlanStep(step: "Read", status: .inProgress)
        plan.advance(to: 1)
        #expect(plan.replace([item], base: 0, input: 1, updateID: "call-1") == .accepted)
        #expect(plan.replace([item], base: 0, input: 1, updateID: "call-1") == .duplicate)
        #expect(plan.replace([], base: 0, input: 1, updateID: "call-2") == .conflict)
        #expect(plan.steps == [item] && plan.version == 1 && published == 1)
        plan.advance(to: 2)
        #expect(plan.replace([], base: 1, input: 1, updateID: "call-3") == .superseded)
        #expect(plan.replace([item, item], base: 1, input: 2, updateID: "call-4") == .invalid)
        #expect(plan.replace([.init(step: "  ", status: .pending)], base: 1, input: 2, updateID: "call-5") == .invalid)
        #expect(plan.replace([], base: 1, input: 2, updateID: "call-6") == .accepted)
        #expect(plan.steps.isEmpty && plan.authoredAt == 2 && published == 2)
        plan.clear(ending: false)
        #expect(plan.replace([item], base: 3, input: 2, updateID: "call-7") == .superseded)
        plan.advance(to: 3)
        #expect(plan.replace([item], base: 3, input: 3, updateID: "call-8") == .accepted)
        plan.clear(ending: true)
        plan.advance(to: 4)
        #expect(plan.replace([item], base: 5, input: 4, updateID: "call-9") == .superseded)
        #expect(plan.steps.isEmpty && plan.authoredAt == nil)
    }

    @Test func aLatePipeWriteRechecksGrantAgeAndLiveViewMetadata() {
        let binding = MCPServerBinding(
            name: "openhoot_computer_use", displayName: "Computer Use", connectorID: .official("computer-use"),
            connectionID: UUID(), transport: .http(url: URL(string: "http://127.0.0.1:4210/local")!, headers: [:]))
        let access = AgentConnectorAccess(servers: [binding])
        var screen = TaskScreen(app: "Canvas", bundleID: nil, window: "A", focused: nil, selection: "Private context")
        let view = UUID().uuidString
        screen.liveView = .init(id: view, width: 800, height: 600)
        let frame = VoiceInput.Frame(capturedAt: 10, screen: screen, image: Data([255, 216, 255, 1, 255, 217]))
        let token = VoiceInput.FrameAccess()
        let input = VoiceInput(revision: 1, text: "Point", frames: [frame], frameAccess: token)
        let first = input.content(access: access, now: 12)
        #expect(first.pictures.count == 1 && first.prompt.contains(view))
        #expect(input.content(access: nil, now: 12).prompt == "Point")
        #expect(input.content(access: access, now: 4011).prompt == "Point")
        token.revoke()
        #expect(input.content(access: access, now: 12).prompt == "Point")
        #expect(input.content(access: access, now: 12).pictures.isEmpty)
    }

    @Test func modelToolReturnsTheLatestVersionWithoutExposingConnectorSecrets() throws {
        let tools = VoiceSessionTools()
        let plan = tools.plan
        plan.advance(to: 1)
        let voice = VoiceExecution(input: .init(revision: 1, text: "Read"), opened: { _ in }, tools: tools)
        let tool = VoiceExecution.planTool
        #expect(tool["name"] as? String == "session_plan")
        #expect(JSONSerialization.isValidJSONObject(tool))
        func request(_ id: String, _ args: [String: Any]) throws -> (Bool, String) {
            let response = voice.handlePlan(["callId": id, "arguments": args], inputRevision: 1) {
                $0.replacingOccurrences(of: "private", with: "[redacted]")
            }
            let contents = try #require(response["contentItems"] as? [[String: String]])
            return (response["success"] as? Bool == true, try #require(contents.first?["text"]))
        }
        let replace: [String: Any] = [
            "operation": "replace", "baseVersion": 0,
            "plan": [["step": "Read\n private", "status": "inProgress"], ["step": "Report", "status": "pending"]],
        ]
        let accepted = try request("edit", replace)
        #expect(accepted.0 && !accepted.1.contains("private"))
        #expect(plan.steps.map(\.step) == ["Read [redacted]", "Report"])
        let replay = try request("edit", replace)
        #expect(replay.0 && replay.1.contains("duplicate"))
        let stale = try request("stale", replace)
        #expect(!stale.0 && stale.1.contains("conflict"))
        let read = try request("read", ["operation": "read"])
        #expect(read.0 && read.1.contains("[redacted]") && read.1.contains("Report"))
        let invalid = try request(
            "malformed",
            [
                "operation": "replace", "baseVersion": 1, "plan": [["step": "Other", "status": "unknown"]],
            ])
        #expect(!invalid.0 && plan.version == 1)
    }
}
