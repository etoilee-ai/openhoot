import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootModelLibrary
import SwiftUI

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
        if let model = models.polishPickerModel, models.needsDownload(model) {
            return L10n.text("下载完成前保留原文", "Keeps the original text until the model is ready.")
        }
        return L10n.text("在这台 Mac 上整理语音输入文字", "Clean up dictation on this Mac")
    }
}
