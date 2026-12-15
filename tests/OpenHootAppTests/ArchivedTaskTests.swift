import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootPresentation

@MainActor
struct ArchivedTaskTests {
    private func task(_ id: String, seq: Int, status: TaskSnapshot.Status) -> TaskSnapshot {
        TaskSnapshot(
            id: id, seq: seq, origin: .user, kind: .note, title: id, dispatchText: "正在整理",
            status: status, startedAt: Double(seq) * 1000, revision: 1)
    }

    @Test func tasksPageKeepsArchivedTasksWithoutWakingTheIsland() throws {
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720,
                topY: 900, screenWidth: 1440))
        let wire = try JSONEncoder().encode(CoreMessage.taskArchived(task("old", seq: 1, status: .done)))
        model.apply(try JSONDecoder().decode(CoreMessage.self, from: wire))
        #expect(model.allTasks.map(\.id) == ["old"])
        #expect(model.tasks.isEmpty && !model.busy)

        model.apply(.task(task("new", seq: 2, status: .done)))
        model.apply(.taskArchived(task("new", seq: 2, status: .done)))
        #expect(model.allTasks.map(\.id) == ["new", "old"])
        model.apply(.tasksCleared(ids: ["new"]))
        #expect(model.tasks.isEmpty)
        #expect(Set(model.allTasks.map(\.id)) == ["old", "new"])

        model.apply(.taskArchived(task("new", seq: 2, status: .done)))
        #expect(model.allTasks.count == 2)
    }
}
