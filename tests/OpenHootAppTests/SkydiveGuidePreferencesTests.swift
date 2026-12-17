import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import SwiftUI
import Synchronization
import Testing

@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct SkydiveGuidePreferencesTests {
    private func guide(_ app: String) throws -> SkydiveGuideRecord {
        let field = try #require(SkydiveAffordance(role: "textfield", label: "Heading", region: "Form"))
        let control = try #require(SkydiveAffordance(role: "button", label: "Rename", shortcut: "⌘R"))
        return SkydiveGuideRecord(
            scope: SkydiveSurfaceInfo.digest(app), name: app, page: "panel", revision: "1", kind: .skill,
            control: control,
            steps: [
                .init(operation: "click", control: control), .init(operation: "type", control: field, state: "focused"),
            ],
            successes: 4, failures: 1, uses: 5, status: .review, effect: "textfield", issue: .changed)
    }

    @Test func readsAuthorizeOnlyTheirOwnScopeAndDeletionRevokesOpenWriters() async throws {
        let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let store = SkydiveGuideStore(home: home)
        let learning = SkydiveLearningPreferences()
        let archive = Mutex(Data())
        learning.connect(
            load: { archive.withLock { $0 } }, save: { bytes in archive.withLock { $0 = bytes } },
            clear: { archive.withLock { $0 = Data() } })
        learning.connectGuides(
            read: store.records, save: store.save, search: store.search, remove: store.remove, clear: store.clear)
        let site = try guide("records.example")
        let app = try guide("Editor")
        try store.save([site])
        await learning.refresh()
        #expect(learning.guideRecords == [site])
        #expect(await learning.guides(for: site.scope).isEmpty)
        learning.setEnabled(true)
        learning.saveGuides([app])
        _ = await learning.load()
        #expect(await learning.guides(for: site.scope) == [site])
        learning.saveGuides([app])
        #expect(await learning.guides(for: app.scope).isEmpty)
        #expect(learning.guideRevision == 0)
        learning.saveGuides([app])
        await learning.searchGuides("Edit")
        #expect(learning.guideRevision == 1 && learning.archiveRevision == 0)
        #expect(learning.guideRecords == [app])
        // A hidden selection and late updates cannot affect data outside the visible result.
        learning.remove([.guide(app.id), .guide(site.id)])
        learning.saveGuides([app])
        await learning.refresh()
        #expect(learning.guideRecords == [site])
        #expect(try store.records(scope: app.scope).isEmpty)
        learning.setEnabled(false)
        learning.clear()
        try await eventually("clear guide records") { !learning.busy }
        #expect(learning.cleared && learning.guideRecords.isEmpty && !learning.failed)
        #expect(try store.search("").isEmpty)
    }

    @Test func failedGuideReadCannotBeOverwrittenOrMaskedBySuccessfulArchiveSave() async throws {
        let learning = SkydiveLearningPreferences()
        let app = try guide("Editor")
        let readable = Mutex(true)
        learning.connect(load: { Data() }, save: { _ in }, clear: {})
        learning.connectGuides(
            read: { _ in
                guard readable.withLock({ $0 }) else { throw CocoaError(.fileReadCorruptFile) }
                return [app]
            },
            save: { _ in Issue.record("No guide writes after a failed lookup") },
            search: { _ in [app] }, remove: { _ in }, clear: { throw CocoaError(.fileWriteNoPermission) })
        learning.setEnabled(true)
        _ = await learning.load()
        #expect(await learning.guides(for: app.scope) == [app])
        readable.withLock { $0 = false }
        #expect(await learning.guides(for: app.scope).isEmpty)
        learning.saveGuides([app])
        learning.save(Data())
        try await eventually("archive write") { !learning.busy }
        #expect(learning.failed)
        await learning.refresh()
        #expect(!learning.failed && learning.guideRecords == [app])
        learning.clear()
        try await eventually("partial deletion") { !learning.busy }
        #expect(learning.failed && !learning.cleared && learning.guideRecords == [app])
    }

    @Test func managementShowsSkillEvidenceAndCanSelectWhileLearningIsOff() async throws {
        let session = SkydivePresentation()
        session.learning.setEnabled(false)
        let app = try guide("Sample")
        #expect(SkydiveLearningFilter.review.includes(app) && SkydiveLearningFilter.skills.includes(app))
        #expect(!SkydiveLearningFilter.controls.includes(app) && !SkydiveLearningFilter.demonstrations.includes(app))
        session.learning.connect(load: { Data() }, save: { _ in }, clear: {})
        session.learning.connectGuides(
            read: { _ in [] }, save: { _ in Issue.record("Do not save") }, search: { _ in [app] },
            remove: { _ in Issue.record("Unexpected removal") }, clear: {})
        await session.learning.refresh()
        let selected = Mutex(Set<SkydiveLearnedRecord.ID>())
        let selection = Binding(get: { selected.withLock { $0 } }, set: { value in selected.withLock { $0 = value } })
        let view = VStack {
            SkydiveLearningRows(session: session, selection: selection) { _ in Issue.record("Unexpected deletion") }
        }
        .frame(width: 520)
        .environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: .init(origin: .zero, size: host.fittingSize), styleMask: [.borderless],
            backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await waitForLayout(in: host) { accessibilityNode("skydive.learning.select", in: host) != nil }
        let checkbox = try #require(accessibilityNode("skydive.learning.select", in: host))
        let label = (checkbox.accessibilityLabel?() ?? "") + (checkbox.accessibilityTitle?() ?? "")
        #expect(label.contains("Heading") && label.contains("⌘R") && label.contains(app.statusTitle))
        #expect(label.contains(L10n.text("界面已变化", "Interface changed")) && !label.contains(app.scope))
        try #require(checkbox.accessibilityPerformPress?() == true)
        #expect(selected.withLock { $0 } == [.guide(app.id)])
        #expect(!session.learning.enabled && !window.isVisible)
    }
}
