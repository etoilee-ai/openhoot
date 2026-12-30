import OpenHootDesktop
import OpenHootInterface
import SwiftUI

package struct IntentModelSettingsView: View {
    let models: IntentModels

    nonisolated static var title: String { L10n.text("意图识别", "Intent detection") }

    var card: AgentModelSettingsCard<AgentModelControls> {
        AgentModelSettingsCard(
            agent: models.agent, description: L10n.text("下次录音时生效", "Applies to the next recording"),
            select: models.select
        ) {
            AgentModelControls(models: models)
        }
    }

    package var body: some View {
        VStack(alignment: .leading, spacing: MainTheme.controlGap) {
            card
            if let error = models.error {
                Text(error).foregroundStyle(MainTheme.danger).font(.callout).textSelection(.enabled)
            }
            if models.options != nil {
                Text(
                    L10n.text(
                        "转写文字由这台 Mac 上的 Agent 账号发送给模型服务商。",
                        "Transcript text is sent to the model provider using the agent account on this Mac.")
                )
                .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
                .lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The recording and polish pages own their selections locally. Task execution uses the helper's snapshot.
struct AgentModelControls: View {
    let models: IntentModels
    @Environment(\.scenePhase) private var scenePhase

    var rows: AgentModelRows? {
        guard let agent = models.agent, let options = models.options else { return nil }
        return AgentModelRows(
            agent: agent, model: options.model, effort: options.effort, fast: options.fast,
            catalog: models.catalog, refresh: models.invalidateCatalog,
            selectModel: { models.setModel($0.id) }, setEffort: models.setEffort, setFast: models.setFast)
    }

    var body: some View {
        if let rows {
            rows.task(id: models.catalogVersion) { await models.loadCatalog() }
                .onChange(of: scenePhase) { _, phase in if phase == .active { models.invalidateCatalog() } }
        }
    }
}
