import Foundation
import SwiftUI
import Testing

@testable import OpenHootContracts
@testable import OpenHootPresentation
@testable import OpenHootViews

@Suite @MainActor
struct TaskSteeringTests {
    private func model() -> ActivityOverlayModel {
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6, centerX: 720,
                topY: 900, screenWidth: 1440))
        model.setConnected(true)
        return model
    }

    private func running(_ id: String = "a") -> TaskSnapshot {
        var task = TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .code, title: "Check tests",
            dispatchText: "Check tests", status: .running, startedAt: 1, revision: 3)
        task.steeringID = "turn-" + id
        return task
    }

    @Test func onlyTheLatestSpokenRequestShowsTheReceivingTask() throws {
        let model = model()
        model.apply(.task(running()))
        model.apply(.wake(id: "old"))
        model.apply(.wake(id: "latest"))
        model.apply(.openHootTaskGuided(wakeID: "old", taskID: "a"))
        #expect(model.toast == nil)
        model.apply(.openHootTaskEnded(wakeID: "latest", dispatched: true))
        model.apply(.openHootTaskGuided(wakeID: "latest", taskID: "a"))
        guard case .info(let text, _) = model.toast else {
            Issue.record("Missing task receipt")
            return
        }
        #expect(text.english.contains("Check tests"))
    }
}
