import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct TaskModelSettingsView: View {
    let overlay: ActivityOverlayModel
    let fetchCatalog: IntentModels.FetchCatalog?
    let send: (AppMessage) -> Void

    nonisolated static var title: String { L10n.text("任务执行", "Agent tasks") }

    static func summary(_ snapshot: ExecutorsSnapshot?) -> String {
        guard let snapshot else { return L10n.text("正在连接核心…", "Connecting to the core…") }
        guard let model = snapshot.preferredTaskModel else {
            return snapshot.storageErrorText()
                ?? L10n.text("请更新 OpenHoot 以设置任务模型。", "Update OpenHoot to choose a task model.")
        }
        if model.effective == "default" { return snapshot.preferred.defaultModelTitle }
        return "\(AgentSetup.name(snapshot.preferred)) · \(model.effective)"
    }

    var body: some View {
        let snapshot = overlay.currentExecutors
        let session = overlay.executorSessionID
        VStack(alignment: .leading, spacing: MainTheme.controlGap) {
            if let snapshot, let model = snapshot.preferredTaskModel {
                TaskModelPicker(
                    agent: snapshot.preferred, hasExplicitPreference: snapshot.hasExplicitPreference != false,
                    model: model, fetchCatalog: fetchCatalog
                ) { message in
                    // A delayed picker action or catalog reply belongs to the original agent and session.
                    guard overlay.executorSessionID == session,
                        overlay.currentExecutors?.preferred == snapshot.preferred
                    else { return }
                    send(message)
                }
                .id(snapshot.preferred)
                .id(session)
            } else if snapshot?.storageErrorText() == nil {
                Text(Self.summary(snapshot)).font(.callout).foregroundStyle(MainTheme.muted)
            }
            if let error = snapshot?.storageErrorText() {
                Text(error).font(.callout).foregroundStyle(MainTheme.danger).textSelection(.enabled)
            }
        }
    }
}

private struct TaskModelPicker: View {
    let agent: ExecutorsSnapshot.ID
    let hasExplicitPreference: Bool
    let model: ExecutorTaskModel
    let fetchCatalog: IntentModels.FetchCatalog?
    let send: (AppMessage) -> Void
    @Environment(\.scenePhase) private var scenePhase
    @State private var catalog = IntentModels.Catalog.idle
    @State private var refreshID = 0
    @State private var catalogRequest: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: MainTheme.controlGap) {
            AgentModelSettingsCard(
                agent: agent, hasExplicitPreference: hasExplicitPreference,
                description: L10n.text("下次执行任务时生效", "Applies to the next task run"),
                select: { send(.executorPrefer($0)) }
            ) {
                AgentModelRows(
                    agent: agent, model: model.effective, effort: model.effort, fast: model.fast,
                    catalog: catalog, refresh: { refreshID += 1 },
                    selectModel: { send(.executorSetModel(agent, model: $0.id, tuning: requiredTuning(for: $0))) },
                    setEffort: { send(.executorSetModel(agent, model: nil, tuning: .init(effort: $0))) },
                    setFast: { send(.executorSetModel(agent, model: nil, tuning: .init(fast: $0))) })
            }
            if model.hasOverrides {
                Button(L10n.text("恢复默认设置", "Restore defaults")) {
                    send(.executorSetModel(agent, model: nil))
                }.buttonStyle(MainButtonStyle()).accessibilityIdentifier("taskModel.restore")
            }
        }
        .task(id: refreshID) {
            let request = UUID()
            catalogRequest = request
            catalog = .loading
            do {
                guard let fetchCatalog else { throw URLError(.cannotConnectToHost) }
                let choices = try await fetchCatalog(agent) { choices in
                    if !Task.isCancelled, catalogRequest == request { catalog = .ready(choices) }
                }
                if !Task.isCancelled, catalogRequest == request { catalog = .ready(choices) }
            } catch {
                if !Task.isCancelled, catalogRequest == request {
                    if case .ready = catalog { return }
                    catalog = .failed(error.localizedDescription)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in if phase == .active { refreshID += 1 } }
        .onChange(of: catalog.choices.first { $0.id == model.effective }) { _, choice in
            // Reconcile a saved choice with this account's catalog. Viewing inherited defaults is read-only.
            guard model.effective != "default", model.hasOverrides, let choice, let tuning = requiredTuning(for: choice)
            else { return }
            send(.executorSetModel(agent, model: nil, tuning: tuning))
        }
    }

    private func requiredTuning(for choice: IntentModelOption) -> ExecutorTaskTuning? {
        guard choice.id != "default", let effort = model.effort else { return nil }
        let supported = agent.supportedEffort(effort, for: choice)
        var tuning = ExecutorTaskTuning()
        if supported != effort { tuning.effort = supported }
        if model.fast && choice.supportsFast == false { tuning.fast = false }
        return tuning == .init() ? nil : tuning
    }
}
