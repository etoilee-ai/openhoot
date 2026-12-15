import Foundation
import Observation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootInterface

extension ExecutorsSnapshot.ID {
    package var defaultModelTitle: String {
        let name = self == .codex ? "Codex" : "Claude Code"
        return L10n.text("\(name) 默认", "\(name) default")
    }

    package func efforts(for choice: IntentModelOption?) -> [String] {
        guard let available = choice?.efforts else { return efforts }
        return efforts.filter { $0 == "default" || available.contains($0) }
    }

    package func supportedEffort(_ current: String, for choice: IntentModelOption) -> String {
        let available = efforts(for: choice)
        if available.contains(current) { return current }
        return choice.defaultEffort.flatMap { available.contains($0) ? $0 : nil } ?? "default"
    }
}

@MainActor @Observable
package final class IntentModels {
    package typealias Source = IntentModelSettings.Source
    package typealias Options = IntentModelSettings.Options
    package typealias FetchCatalog =
        @MainActor (
            ExecutorsSnapshot.ID, @escaping @MainActor ([IntentModelOption]) -> Void
        ) async throws -> [IntentModelOption]
    package enum Catalog: Equatable {
        case idle, loading
        case ready([IntentModelOption])
        case failed(String)

        package var choices: [IntentModelOption] {
            if case .ready(let choices) = self { return choices }
            return []
        }

        /// Following the CLI is available even before its catalog loads. Keep any capabilities
        /// the CLI reports for its own default entry.
        package var selectableModels: [IntentModelOption] {
            let models = choices
            let follow = models.first { $0.id == "default" } ?? .init(id: "default", name: "default")
            return [follow] + models.filter { $0.id != "default" }
        }
    }

    private let store: IntentModelStore
    private var selection: IntentModelSettings?
    package private(set) var error: String?
    package var onChange: (() -> Void)?
    package var fetchCatalog: FetchCatalog?
    package private(set) var catalog = Catalog.idle
    package private(set) var catalogVersion = 0
    @ObservationIgnored private var catalogRequest: UUID?

    package init(home: URL) {
        store = IntentModelStore(home: home)
        refresh()
    }

    package var source: Source? { selection?.source }
    /// The local agent intent detection runs on: a spoken task needs it before anything else.
    package var agent: ExecutorsSnapshot.ID? { source }
    package var options: Options? { selection?.options }
    package var sourceName: String {
        switch source {
        case .codex: "Codex"
        case .claude: "Claude Code"
        case nil: L10n.text("不可用", "Unavailable")
        }
    }
    package var summary: String {
        guard let agent, let model = options?.model else { return sourceName }
        return model == "default" ? agent.defaultModelTitle : "\(sourceName) · \(model)"
    }

    package var choices: [IntentModelOption] { catalog.choices }
    package var selectedChoice: IntentModelOption? { choices.first { $0.id == options?.model } }
    package var efforts: [String] { source?.efforts(for: selectedChoice) ?? [] }

    package func invalidateCatalog() {
        catalogRequest = nil
        catalog = .idle
        catalogVersion += 1
    }

    package func loadCatalog() async {
        guard let agent else { return }
        let request = UUID()
        catalogRequest = request
        catalog = .loading
        do {
            guard let fetchCatalog else { throw URLError(.cannotConnectToHost) }
            let choices = try await fetchCatalog(agent) { choices in
                guard !Task.isCancelled, self.catalogRequest == request else { return }
                self.catalog = .ready(choices)
            }
            guard !Task.isCancelled, catalogRequest == request else { return }
            catalog = .ready(choices)
            if let selectedChoice, selectedChoice.id != "default" { applyModel(selectedChoice) }
        } catch {
            guard !Task.isCancelled, catalogRequest == request else { return }
            if case .ready = catalog { return }
            catalog = .failed(error.localizedDescription)
        }
    }

    package func refresh() {
        let previous = selection?.source
        defer { if previous != selection?.source { invalidateCatalog() } }
        do {
            selection = try store.load()
            error = nil
        } catch {
            selection = nil
            self.error = L10n.text("设置无法读取，请重新选择模型。", "Settings could not be read. Select a model again.")
        }
    }

    /// Onboarding ends with the chosen agent unable to run while the other one can: intent
    /// detection moves to the one that works, so the first spoken task is understood.
    package func preferReady(_ executors: ExecutorsSnapshot?) {
        func ready(_ source: Source) -> Bool {
            executors?.executors.contains { $0.id.rawValue == source.rawValue && $0.state == .ready } == true
        }
        guard let source, !ready(source), let other = Source.allCases.first(where: ready) else { return }
        select(other)
    }

    package func select(_ source: Source) {
        let previous = selection?.source
        var next = selection ?? .init()
        next.source = source
        if save(next), source != previous { invalidateCatalog() }
    }

    @discardableResult
    package func setModel(_ id: String) -> Bool {
        guard let choice = catalog.selectableModels.first(where: { $0.id == id }) else {
            error = L10n.text("请从当前列表中选择模型。", "Choose a model from the current list.")
            return false
        }
        return applyModel(choice)
    }

    @discardableResult
    private func applyModel(_ choice: IntentModelOption) -> Bool {
        guard let source else { return false }
        return update {
            $0.model = choice.id
            guard choice.id != "default" else { return }
            $0.effort = source.supportedEffort($0.effort, for: choice)
            if choice.supportsFast == false { $0.fast = false }
        }
    }

    package func setEffort(_ effort: String) {
        if efforts.contains(effort) { update { $0.effort = effort } }
    }
    package func setFast(_ fast: Bool) {
        if !fast || selectedChoice?.supportsFast != false { update { $0.fast = fast } }
    }

    @discardableResult
    private func update(_ edit: (inout Options) -> Void) -> Bool {
        guard var next = selection else { return false }
        switch next.source {
        case .codex: edit(&next.codex)
        case .claude: edit(&next.claude)
        }
        guard next != selection else { return true }
        return save(next)
    }

    @discardableResult
    private func save(_ next: IntentModelSettings) -> Bool {
        do {
            try store.save(next)
            selection = next
            error = nil
            onChange?()
            return true
        } catch {
            self.error = L10n.text("保存失败：", "Could not save: ") + error.localizedDescription
            return false
        }
    }
}
