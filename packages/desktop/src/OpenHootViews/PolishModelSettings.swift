import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootModelLibrary
import SwiftUI

/// Both entry points use the active model choice, including changes in the advanced model menu.
struct PolishPriorityPicker: View {
    let models: TranscriptionModels
    let captureBusy: Bool

    static var title: String { L10n.text("润色模式", "Polish mode") }

    var description: String {
        if models.dictationSettingsError != nil { return models.dictationStatus }
        if !models.canChooseSpeed {
            return L10n.text(
                "在「AI 模型」中下载本机润色模型后可选「速度优先」。",
                "Download a local polish model under AI models to use Speed.")
        }
        switch models.polishPriority {
        case .quality:
            return L10n.text(
                "使用 AI 订阅润色，开启校对时会结合录音核对用词。",
                "Polish with your AI subscription. With proofreading on, audio helps check wording.")
        case .speed:
            if !models.canChooseQuality {
                return L10n.text(
                    "当前使用本机润色。连接 AI 订阅后可选「质量优先」。",
                    "Polishing on this Mac. Connect an AI subscription to use Quality.")
            }
            return L10n.text("使用本机模型润色，减少写入前的等待。", "Polish on this Mac to insert text sooner.")
        case nil:
            return L10n.text("已关闭润色，选择模式即可开启。", "Polish is off. Select a mode to turn it on.")
        }
    }

    private var unavailable: Set<PolishPriority?> {
        var options = Set<PolishPriority?>()
        if !models.canChooseSpeed { options.insert(.speed) }
        if !models.canChooseQuality { options.insert(.quality) }
        return options
    }

    var body: some View {
        MainSegmentedControl<PolishPriority?>(
            options: [(.speed, L10n.text("速度优先", "Speed")), (.quality, L10n.text("质量优先", "Quality"))],
            selection: models.polishPriority, disabledOptions: unavailable
        ) { priority in
            if let priority { models.choosePolishPriority(priority) }
        }
        .disabled(captureBusy || models.busyID != nil || models.dictationSettingsError != nil)
        .help(description)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Self.title)
        .accessibilityHint(description)
        .accessibilityIdentifier("dictation.polishPriority")
    }
}

struct PolishPrioritySetting: View {
    let models: TranscriptionModels
    let captureBusy: Bool

    var body: some View {
        let picker = PolishPriorityPicker(models: models, captureBusy: captureBusy)
        SettingsControlRow(PolishPriorityPicker.title, description: picker.description) { picker }
    }
}

struct PolishModelSettings: View {
    let models: TranscriptionModels
    @State private var editingPrompt: LocalSpeechModel?
    @State private var deletion: ModelFileDeletion?

    var body: some View {
        VStack(spacing: 0) {
            if let model = models.polishPickerModel, model.polish?.allowsCustomPrompt == true {
                SettingsDivider()
                SettingsControlRow(L10n.text("润色提示词", "Polish instructions"), description: model.variantName) {
                    Button(L10n.text("编辑提示词", "Edit instructions")) { editingPrompt = model }
                        .buttonStyle(MainButtonStyle())
                        .accessibilityIdentifier("polish.editInstructions")
                }
            }
            let downloads = models.polishModels.filter { models.installed[$0.id] != nil }
            if !downloads.isEmpty {
                Menu(L10n.text("移除润色模型…", "Remove a polish model…")) {
                    ForEach(LocalModelGroup.grouping(downloads)) { group in
                        if group.variants.count == 1 {
                            removeButton(group.preferred, title: group.preferred.variantName)
                        } else {
                            Menu(group.preferred.name) {
                                ForEach(group.variants) { model in removeButton(model, title: model.quantization) }
                            }
                        }
                    }
                }.menuStyle(.borderlessButton).fixedSize().disabled(models.busyID != nil)
                    .frame(maxWidth: .infinity, alignment: .trailing).padding(.horizontal, MainTheme.cardInset).padding(
                        .bottom, MainTheme.rowInset)
            }
        }
        .sheet(item: $editingPrompt) { model in PolishPromptEditor(models: models, model: model) }
        .confirmModelRemoval(models: models, deletion: $deletion)
    }

    private func removeButton(_ model: LocalSpeechModel, title: String) -> some View {
        Button(title) {
            if let location = models.installed[model.id] {
                deletion = ModelFileDeletion(model: model, location: location)
            }
        }.disabled(models.isPinned(model))
    }
}

struct PolishModelRow: View {
    let models: TranscriptionModels
    let width: CGFloat

    var body: some View {
        SettingsControlRow(L10n.text("润色模型", "Polish model"), description: description) {
            MainMenuButton(title: models.polishName, width: width) {
                DictationModelMenu(models: models, kind: .polish)
            }
            .help(models.polishName).accessibilityLabel(L10n.text("润色模型", "Polish model"))
            .accessibilityIdentifier("dictation.polishModel")
            .accessibilityValue(models.polishName).disabled(models.busyID != nil)
        }
    }

    private var description: String {
        if models.dictation.polish == .off { return L10n.text("直接写入原始语音输入", "Insert the original transcript") }
        if models.polishProvider != nil {
            return L10n.text("使用 AI 订阅润色，关闭校对后仍然生效。", "Your AI subscription can polish text with proofreading off.")
        }
        if let model = models.polishPickerModel, models.needsDownload(model) {
            return L10n.text("下载完成前保留原文", "Keeps the original text until the model is ready.")
        }
        if models.polishMode == .recommended { return models.subscriptionPolishDescription }
        if models.polishMode == .codex || models.polishMode == .claude {
            return L10n.text("AI 订阅暂不可用，当前在本机润色。", "Your AI subscription is unavailable. Using local polish.")
        }
        return L10n.text("在这台 Mac 上整理语音输入文字", "Clean up dictation on this Mac")
    }
}
