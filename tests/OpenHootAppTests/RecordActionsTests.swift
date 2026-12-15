import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootInterface
@testable import OpenHootPresentation

/// Delete, Dismiss, Remove, the Sign out confirmation and the runner Mac's settings (P5, desktop).
@MainActor
struct RecordActionsTests {
    private static let thisMac = "00000000-0000-4000-8000-00000000000a"
    private static let miniID = "00000000-0000-4000-8000-00000000000b"
    private static let phoneID = "00000000-0000-4000-8000-00000000000c"

    @MainActor private final class Fixture {
        let model = RecordActions()
        var sent: [String] = []
        init() {
            model.available = true
            model.send = { [unowned self] in self.sent.append(RecordActionsTests.json($0)) }
        }
    }

    fileprivate static func json(_ message: AppMessage) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return String(decoding: try! encoder.encode(message), as: UTF8.self)
    }

    private static func task(
        _ id: String = "t00000001", status: TaskSnapshot.Status = .done, remote: TaskRemoteSnapshot? = nil,
        source: RecordSource? = nil
    ) -> TaskSnapshot {
        var task = TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .code, title: "Fix the build", dispatchText: "Fix the build",
            status: status, progress: nil, summary: nil, detail: nil, startedAt: 1, finishedAt: 2)
        task.remote = remote
        task.source = source
        return task
    }

    @Test func deletingAsksFirstAndSendsRecordDeleteOnlyForThisMacsFinishedRecords() {
        let fixture = Fixture()
        let model = fixture.model
        let replica = RecordSource(deviceId: Self.phoneID, deviceName: "iPhone")
        #expect(!model.canDelete(Self.task(status: .running)))
        // A waiting or asking task is cancelled first, which undoes what its agent arranged.
        #expect(!model.canDelete(Self.task(status: .waiting)))
        #expect(!model.canDelete(Self.task(status: .asking)))
        #expect(!model.canDelete(Self.task(source: replica)))

        model.requestDelete(Self.task())
        #expect(model.dialog == .deleteTask(id: "t00000001"))
        #expect(fixture.sent.isEmpty)
        model.confirmDialog()
        #expect(model.dialog == nil)
        #expect(fixture.sent == [#"{"id":"t00000001","kind":"task","type":"record.delete"}"#])

        let ranElsewhere = Self.task(
            "t00000002", remote: .init(deviceId: Self.miniID, deviceName: "Mac mini", phase: nil))
        model.requestDelete(ranElsewhere)
        #expect(model.dialog == .deleteTask(id: "t00000002"))
        model.dialog = nil
    }

}
