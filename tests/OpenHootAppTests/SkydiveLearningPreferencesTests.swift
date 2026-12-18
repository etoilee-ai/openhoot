import Foundation
import OpenHootContracts
import Synchronization
import Testing

@testable import OpenHootPresentation

@MainActor
struct SkydiveLearningPreferencesTests {
    @Test func learningStartsOnRespectsSavedChoicesAndDeletesAfterQueuedWrites() async throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let model = SkydivePresentation()
        model.load(from: defaults)
        let learning = model.learning
        let bytes = Mutex(Data([1]))
        learning.connect(
            load: { bytes.withLock { $0 } }, save: { data in bytes.withLock { $0 = data } },
            clear: { bytes.withLock { $0 = Data() } })
        #expect(learning.enabled)
        #expect(await learning.load() == Data([1]))
        learning.save(Data([2]))
        learning.save(Data([3]))
        #expect(await learning.load() == Data([3]))
        #expect(learning.archiveRevision == 2 && learning.guideRevision == 0)
        learning.setEnabled(false)
        #expect(await learning.load() == nil)
        let restored = SkydivePresentation()
        restored.load(from: defaults)
        #expect(!restored.learning.enabled)
        learning.save(Data([4]))
        #expect(bytes.withLock { $0 } == Data([3]))
        learning.setEnabled(true)
        restored.load(from: defaults)
        #expect(restored.learning.enabled)
        _ = await learning.load()
        learning.save(Data([5]))
        learning.clear()
        learning.save(Data([6]))
        #expect(await learning.load() == Data())
        #expect(learning.cleared)
    }

    @Test func unreadableMemoryDoesNotBlockListeningOrEnableWrites() async {
        let learning = SkydiveLearningPreferences()
        learning.connect(
            load: { throw CocoaError(.fileReadCorruptFile) },
            save: { _ in Issue.record("Unexpected write") }, clear: {})
        learning.setEnabled(true)
        #expect(await learning.load() == nil)
        #expect(learning.failed)
        learning.save(Data([7]))
        _ = await learning.load()
    }

    @Test func disablingStopsTheSessionAndSkipsAutomaticArchiveAndGuideAccess() async throws {
        let model = SkydivePresentation()
        let learning = model.learning
        let calls = Mutex([String]())
        let control = try #require(SkydiveAffordance(role: "button", label: "Library"))
        let row = SkydiveGuideRecord(
            scope: SkydiveSurfaceInfo.digest("sample"), name: "Example", page: "home", revision: "1",
            kind: .capability, control: control)
        learning.connect(
            load: {
                calls.withLock { $0.append("archive read") }
                return Data()
            },
            save: { _ in calls.withLock { $0.append("archive write") } }, clear: {})
        learning.connectGuides(
            read: { _ in
                calls.withLock { $0.append("guide read") }
                return [row]
            },
            save: { _ in calls.withLock { $0.append("guide write") } },
            search: { _ in
                calls.withLock { $0.append("search") }
                return [row]
            }, remove: { _ in }, clear: {})
        model.onStop = { [weak model] in model?.phase = .off }
        model.phase = .listening
        _ = await learning.load()
        #expect(await learning.guides(for: row.scope) == [row])
        // These are enqueued on the main actor but have not started.
        learning.save(Data())
        learning.saveGuides([row])
        model.setLearningEnabled(false)
        #expect(!model.active)
        model.setLearningEnabled(true)
        try await eventually("retire queued writes") { !learning.busy }
        model.setLearningEnabled(false)
        #expect(await learning.load() == nil)
        #expect(await learning.guides(for: row.scope).isEmpty)
        learning.save(Data())
        learning.saveGuides([row])
        guard
            case .start(_, _, _, _, _, _, _, _, _, let archive, _) =
                model.startRequest(UUID(), catalog: Data(), memory: Data([1]))
        else {
            Issue.record("Missing listening request")
            return
        }
        #expect(archive == nil)
        #expect(calls.withLock { $0 } == ["archive read", "guide read"])
        #expect(!learning.busy && !learning.failed && learning.archiveRevision == 0 && learning.guideRevision == 0)
        await learning.searchGuides("Example")
        #expect(learning.guideRecords == [row])
        #expect(calls.withLock { $0 } == ["archive read", "guide read", "search"])
        model.setLearningEnabled(true)
        learning.saveGuides([row])
        #expect(!learning.busy)
        #expect(await learning.load() == Data())
        #expect(await learning.guides(for: row.scope) == [row])
        #expect(calls.withLock { $0 }.suffix(2) == ["archive read", "guide read"])
    }

    private func sample() -> SkydiveMemory {
        let form = SkydiveMemory.Surface(app: 1, build: 2, focus: .textfield, nearby: [.button])
        let menu = SkydiveMemory.Surface(app: 3, build: 4, focus: .menu, nearby: [.menuitem])
        var memory = SkydiveMemory()
        memory.routes = [
            .init(
                surface: form,
                steps: [.init(tool: .type, target: .textfield, evidence: .inputObserved, effect: .textfield)],
                support: 4, day: 3),
            .init(
                surface: menu, steps: [.init(tool: .click, target: .menuitem, evidence: .appeared, effect: .window)],
                support: 2, day: 1),
        ]
        memory.timings = [
            .init(
                transition: .init(surface: form, tool: .click, target: .button, next: .window),
                ticks: 9, repeated: true, day: 2)
        ]
        return memory
    }

    @Test func managementWhileDisabledDeletesOnlySelectedKeysFromTheLatestArchive() async throws {
        var memory = sample()
        let bytes = Mutex(try memory.encoded())
        let resolutions = Mutex(0)
        let learning = SkydiveLearningPreferences()
        learning.connect(
            load: { bytes.withLock { $0 } }, save: { data in bytes.withLock { $0 = data } },
            clear: { bytes.withLock { $0 = Data() } },
            resolve: { _ in
                resolutions.withLock { $0 += 1 }
                return [1: ("Editor", 2, "1.0"), 3: ("Viewer", 9, "2.0")]
            })
        learning.setEnabled(true)
        _ = await learning.load()
        #expect(resolutions.withLock { $0 } == 0)
        learning.setEnabled(false)
        await learning.refresh()
        let rows = learning.records
        try #require(rows.count == 3)
        #expect(rows.map(\.day) == [3, 2, 1])
        #expect(rows.map(\.app) == ["Editor", "Editor", "Viewer"])
        #expect(rows.map(\.version) == ["1.0", "1.0", nil])
        #expect(rows[0].steps == memory.routes[0].steps && rows[0].support == 4 && rows[0].timing == nil)
        #expect(rows[1].steps.isEmpty && rows[1].support == nil && rows[1].timing?.ticks == 9)

        // A newer session updates both scores and changes the on-disk order.
        learning.setEnabled(true)
        _ = await learning.load()
        memory.routes.reverse()
        memory.routes[0].support = 7
        memory.routes[1].support = 5
        memory.timings = nil
        learning.save(try memory.encoded())
        try await eventually("finish authorized save") { !learning.busy }
        learning.setEnabled(false)
        learning.remove([rows[0].id])
        try await eventually("selective removal") { !learning.busy }
        #expect(learning.records.map(\.id) == [rows[2].id])
        #expect(learning.records.first?.support == 7)
        #expect(learning.records.first?.app == "Viewer")
        #expect(resolutions.withLock { $0 } == 1)
        let latest = try SkydiveMemory.decode(bytes.withLock { $0 })
        #expect(latest.routes == [memory.routes[0]] && latest.timings == nil && latest.salt == memory.salt)
        learning.clear()
        try await eventually("management clear") { !learning.busy }
        #expect(learning.cleared && learning.records.isEmpty && !learning.enabled)
    }

    @Test func staleSelectionAndReadFailureNeverOverwriteAnotherArchive() async throws {
        let original = sample()
        let bytes = Mutex(try original.encoded())
        let learning = SkydiveLearningPreferences()
        learning.connect(
            load: { bytes.withLock { $0 } }, save: { _ in Issue.record("Unexpected write") },
            clear: { Issue.record("Unexpected clear") })
        await learning.refresh()
        let ids = Set(learning.records.map(\.id))
        bytes.withLock { $0 = Data([0]) }
        learning.remove(ids)
        try await eventually("unreadable archive") { !learning.busy }
        #expect(learning.failed && Set(learning.records.map(\.id)) == ids)
        await learning.refresh()
        #expect(learning.failed && Set(learning.records.map(\.id)) == ids)

        let replacement = try sample().encoded()
        bytes.withLock { $0 = replacement }
        learning.remove(ids)
        try await eventually("changed salt") { !learning.busy }
        #expect(!learning.failed && learning.records.count == 3)
        #expect(ids.isDisjoint(with: learning.records.map(\.id)))
    }

    @Test func removingTheLastTimingPreservesRoutesAndRevokesTheOldWriter() async throws {
        let memory = sample()
        let initial = try memory.encoded()
        let bytes = Mutex(initial)
        let learning = SkydiveLearningPreferences()
        learning.connect(
            load: { bytes.withLock { $0 } }, save: { data in bytes.withLock { $0 = data } },
            clear: { Issue.record("Unexpected clear") })
        learning.setEnabled(true)
        _ = await learning.load()
        await learning.refresh()
        let timing = try #require(learning.records.first { $0.timing != nil })
        learning.remove([timing.id])
        learning.save(initial)
        let data = try #require(await learning.load())
        let result = try SkydiveMemory.decode(data)
        #expect(result.timings == nil && result.routes == memory.routes)
        #expect(!learning.failed && learning.records.count == 2)
    }
}
