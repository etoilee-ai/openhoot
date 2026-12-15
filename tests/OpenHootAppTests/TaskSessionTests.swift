import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation

/// Continuing a task's agent conversation in Claude or Codex itself (#272): which tasks offer it,
/// the `task.openSession` command, and the Terminal fallback the App writes.
@Suite @MainActor
struct TaskSessionTests {
    private func model() -> ActivityOverlayModel {
        ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720,
                topY: 900, screenWidth: 1440))
    }

    private static func task(
        _ id: String, _ status: TaskSnapshot.Status = .done, executor: String? = "claude"
    ) -> TaskSnapshot {
        var task = TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .research, title: "任务 \(id)",
            dispatchText: "请求 \(id)", status: status, startedAt: 1, revision: 1)
        task.session = executor.map { TaskSessionSnapshot(executor: $0, id: "s-\(id)") }
        return task
    }

    @Test func onlyThisMacsConversationsOfferToContinue() {
        #expect(ActivityOverlayModel.canOpenSession(Self.task("a")))
        #expect(!ActivityOverlayModel.canOpenSession(Self.task("b", executor: nil)))
        var replica = Self.task("c")
        replica.source = RecordSource(deviceId: "phone", deviceName: "iPhone")
        #expect(!ActivityOverlayModel.canOpenSession(replica))
    }

    @Test func theModelAsksOnlyForAFinishedTurnWhileConnected() {
        let model = model()
        var sent: [String] = []
        model.onOpenSession = { sent.append($0.json) }
        model.openSession(Self.task("a"))
        #expect(sent.isEmpty)
        model.setConnected(true)
        model.openSession(Self.task("r", .running))
        model.openSession(Self.task("n", executor: nil))
        model.openSession(Self.task("w", .waiting))
        #expect(sent.count == 1)
        #expect(sent.first?.contains(#""type":"task.openSession""#) == true)
        #expect(sent.first?.contains(#""id":"w""#) == true)
    }

    @Test func copyNamesTheAgent() {
        let claude = TaskSessionSnapshot(executor: "claude", id: "s-1")
        let codex = TaskSessionSnapshot(executor: "codex", id: "th-1")
        #expect(TaskSessionText.continueButton(claude, language: .chinese) == "在 Claude 中继续")
        #expect(TaskSessionText.continueButton(codex, language: .english) == "Continue in Codex")
    }

    @Test func theTerminalFallbackRunsTheResumeFromTheTaskFolder() throws {
        let script = AgentClientHandoff.script(
            ["/Users/me/bin/claude", "--resume", "it's-1"], cwd: "/tmp/spoken tasks/t1/work")
        #expect(
            script
                == "#!/bin/sh\ncd '/tmp/spoken tasks/t1/work' 2>/dev/null\nexec '/Users/me/bin/claude' '--resume' 'it'\\''s-1'\n"
        )
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
            "openhoot-session-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = try AgentClientHandoff.writeScript(
            ["codex", "resume", "th-1"], cwd: nil, taskID: "t1/../x", directory: directory)
        #expect(file.lastPathComponent.hasPrefix("t1x-"))
        #expect(file.pathExtension == "command")
        #expect(file.deletingLastPathComponent().lastPathComponent == "openhoot-continue")
        #expect(FileManager.default.isExecutableFile(atPath: file.path))
        #expect(
            try String(contentsOf: file, encoding: .utf8)
                == "#!/bin/sh\n/bin/rm -f \(AgentClientHandoff.quoted(file.path))\nexec 'codex' 'resume' 'th-1'\n")
    }

    @Test func terminalLaunchMustSucceedBeforeReportingTheSessionOpened() async {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let handoff = TaskSessionHandoff(taskID: "t", executor: "codex", command: ["codex", "resume", "t"])
        let missing = await AgentClientHandoff.open(handoff, directory: directory, findTerminal: { _ in nil })
        #expect(missing == .failed(nil))
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        let failed = await AgentClientHandoff.open(
            handoff, directory: directory, findTerminal: { _ in directory },
            openInTerminal: { _, _, file in
                #expect(FileManager.default.isExecutableFile(atPath: file.path))
                return false
            })
        #expect(failed == .failed(nil))
        let folder = directory.appendingPathComponent("openhoot-continue")
        #expect((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) == [])
        let opened = await AgentClientHandoff.open(
            handoff, directory: directory, findTerminal: { _ in directory },
            openInTerminal: { _, _, _ in true })
        #expect(opened == .opened)
    }

    @Test func theCoresAnswerDecidesWhetherAnythingIsLeftToOpen() async {
        let problem = CoreProblem("task.session_running", text: "")
        #expect(
            await AgentClientHandoff.open(TaskSessionHandoff(taskID: "t", problem: problem))
                == .failed(problem))
        #expect(
            await AgentClientHandoff.open(
                TaskSessionHandoff(taskID: "t", executor: "claude", opened: true))
                == .opened)
        #expect(TaskSessionText.openFailed("codex").chinese.contains("Codex"))
    }
}
