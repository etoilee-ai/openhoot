import Foundation
import Synchronization
import Testing

@testable import OpenHootPresentation

@MainActor
struct SkydiveLearningPreferencesTests {
    @Test func memoryRequiresOptInAndDeletionFollowsQueuedWrites() async throws {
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
        #expect(!learning.enabled)
        #expect(await learning.load() == nil)
        learning.setEnabled(true)
        #expect(await learning.load() == Data([1]))
        learning.save(Data([2]))
        learning.save(Data([3]))
        #expect(await learning.load() == Data([3]))
        let restored = SkydivePresentation()
        restored.load(from: defaults)
        #expect(restored.learning.enabled)
        learning.setEnabled(false)
        learning.save(Data([4]))
        #expect(bytes.withLock { $0 } == Data([3]))
        learning.setEnabled(true)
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
}
