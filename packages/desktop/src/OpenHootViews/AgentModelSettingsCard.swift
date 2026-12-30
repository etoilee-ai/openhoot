import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct AgentModelSettingsCard<Controls: View>: View {
    let agent: ExecutorsSnapshot.ID?
    var hasExplicitPreference = true
    let description: String
    let select: (ExecutorsSnapshot.ID) -> Void
    @ViewBuilder let controls: Controls

    var sourceChoices: some View {
        ForEach(ExecutorsSnapshot.ID.allCases, id: \.self) { id in
            Toggle(isOn: Binding(get: { hasExplicitPreference && agent == id }, set: { if $0 { select(id) } })) {
                Label(AgentSetup.name(id), systemImage: "cpu").labelStyle(.titleAndIcon)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            let name = agent.map(AgentSetup.name) ?? L10n.text("不可用", "Unavailable")
            SettingsControlRow(L10n.text("使用的模型", "Active model"), description: description) {
                MainMenuButton(title: name, systemImage: "cpu", width: SettingsLayout.modelMenuWidth) { sourceChoices }
                    .accessibilityLabel(L10n.text("使用的模型", "Active model"))
                    .accessibilityValue(name)
                    .accessibilityIdentifier("agentModel.source")
            }
            controls
        }
        .background {
            RoundedRectangle(cornerRadius: 12).fill(MainTheme.panel)
                .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(MainTheme.line) }
        }
    }
}

struct AgentModelRows: View {
    let agent: ExecutorsSnapshot.ID
    let model: String
    let effort: String?
    let fast: Bool
    let catalog: IntentModels.Catalog
    let refresh: () -> Void
    let selectModel: (IntentModelOption) -> Void
    let setEffort: @MainActor (String) -> Void
    let setFast: @MainActor (Bool) -> Void

    var modelPicker: AgentModelPickerRow {
        AgentModelPickerRow(agent: agent, current: model, catalog: catalog, refresh: refresh, select: selectModel)
    }

    func effortPicker(_ effort: String) -> MainMenuPicker<String> {
        let efforts = agent.efforts(for: catalog.choices.first { $0.id == model })
        let levels = efforts.contains(effort) ? efforts : [effort] + efforts
        return MainMenuPicker(
            L10n.text("推理强度", "Reasoning effort"),
            options: levels.map {
                .init($0, $0 == "default" ? L10n.text("模型默认", "Model default") : $0, enabled: efforts.contains($0))
            }, selection: Binding(get: { effort }, set: { setEffort($0) }), width: SettingsLayout.modelMenuWidth)
    }

    var body: some View {
        SettingsDivider()
        modelPicker
        if let effort {
            let choice = catalog.choices.first { $0.id == model }
            let efforts = agent.efforts(for: choice)
            SettingsDivider()
            SettingsControlRow(
                L10n.text("推理强度", "Reasoning effort"),
                description: efforts.contains(effort)
                    ? L10n.text("较低强度通常响应更快", "Lower effort usually responds faster")
                    : L10n.text("当前模型不支持所选强度", "The current model does not support the selected effort")
            ) {
                effortPicker(effort)
                    .accessibilityValue(effort == "default" ? L10n.text("模型默认", "Model default") : effort)
                    .accessibilityIdentifier("agentModel.effort")
            }
            SettingsDivider()
            SettingsControlRow(
                "Fast",
                description: fast && choice?.supportsFast == false
                    ? L10n.text(
                        "当前模型不支持 Fast，可在此关闭", "The current model does not support Fast. You can turn it off here.")
                    : L10n.text(
                        "需要模型和账号支持，可能消耗更多额度",
                        "Requires model and account support. May use more credit.")
            ) {
                Toggle("Fast", isOn: Binding(get: { fast }, set: { setFast($0) }))
                    .labelsHidden().toggleStyle(MainSwitchStyle())
                    .disabled(!fast && choice?.supportsFast == false)
                    .accessibilityIdentifier("agentModel.fast")
            }
        }
    }
}

struct AgentModelPickerRow: View {
    let agent: ExecutorsSnapshot.ID
    let current: String
    let catalog: IntentModels.Catalog
    let refresh: () -> Void
    let select: (IntentModelOption) -> Void

    private var selectedName: String? {
        current == "default" ? agent.defaultModelTitle : catalog.choices.first { $0.id == current }?.name
    }

    var body: some View {
        SettingsControlRow(L10n.text("模型", "Model"), description: catalogDescription) {
            HStack(spacing: 8) {
                if catalog == .loading {
                    ProgressView().controlSize(.small)
                } else {
                    Button(action: refresh) { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.plain).help(L10n.text("刷新模型列表", "Refresh model list"))
                        .accessibilityLabel(L10n.text("刷新模型列表", "Refresh model list"))
                }
                MainMenuButton(title: selectedName ?? current, width: SettingsLayout.modelMenuWidth) { modelChoices }
                    .accessibilityLabel(L10n.text("模型", "Model"))
                    .accessibilityValue(selectedName ?? current)
                    .accessibilityIdentifier("agentModel.model")
            }
        }
    }

    var modelChoices: some View {
        ForEach(catalog.selectableModels) { choice in
            Toggle(
                menuTitle(for: choice),
                isOn: Binding(
                    get: { current == choice.id },
                    set: { selected in
                        if selected { select(choice) }
                    }))
        }
    }

    private func menuTitle(for choice: IntentModelOption) -> String {
        guard choice.id == "default" else { return choice.name }
        guard let id = choice.resolvedModel else { return agent.defaultModelTitle }
        let name = catalog.choices.first { $0.id == id }?.name ?? id
        return L10n.text("\(name)（跟随默认）", "\(name) (follow default)")
    }

    private var catalogDescription: String {
        let agent = AgentSetup.name(self.agent)
        switch catalog {
        case .idle, .loading: return L10n.text("正在读取 \(agent) 的模型列表…", "Loading models from \(agent)…")
        case .failed(let detail): return L10n.text("无法读取模型列表。", "Could not load models. ") + detail
        case .ready(let choices) where choices.isEmpty:
            return L10n.text("\(agent) 没有返回其他可选模型。", "\(agent) returned no other models.")
        case .ready where selectedName == nil:
            return L10n.text("当前模型 \(current) 未列在目录中。", "The current model \(current) is absent from this list.")
        case .ready: return L10n.text("来自本机 \(agent) 的可用模型", "Available models from \(agent) on this Mac")
        }
    }
}
