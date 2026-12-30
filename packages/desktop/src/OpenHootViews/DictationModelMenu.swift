import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootModelLibrary
import SwiftUI

extension DictationLanguage {
    var title: String {
        switch self {
        case .chinese: L10n.text("中文", "Chinese")
        case .english: L10n.text("英文", "English")
        case .model: L10n.text("跟随语音输入模型", "Model default")
        }
    }
}

extension TranscriptionModels {
    var selectionModeText: String {
        isCustomSelection ? L10n.text("自定义", "Custom") : L10n.text("自动选择", "Automatic selection")
    }

    var dictationSummary: String {
        if dictationSettingsToRecover != nil { return dictationStatus }
        if polishProvider != nil { return "\(dictation.language.title) · \(polishName)" }
        return "\(dictation.language.title) · \(selectionModeText)"
    }
}

struct DictationLanguageRow: View {
    let models: TranscriptionModels
    let advanced: Bool

    var choices: some View {
        ForEach(DictationLanguage.allCases, id: \.self) { language in
            if advanced || language != .model {
                Toggle(
                    language.title,
                    isOn: Binding(
                        get: { models.dictation.language == language },
                        set: { _ in models.selectDictationLanguage(language) }))
            }
        }
    }

    var body: some View {
        let title = L10n.text("语音输入语言", "Dictation language")
        let selected = models.dictation.language
        SettingsControlRow(
            title,
            description: L10n.text(
                "切换语言时自动选择识别和润色模型", "Changing languages selects speech and polish models automatically.")
        ) {
            MainMenuButton(title: selected.title, width: SettingsLayout.modelMenuWidth) { choices }
                .accessibilityLabel(title).accessibilityValue(selected.title)
                .accessibilityIdentifier("dictation.language")
                .disabled(models.busyID != nil)
        }
    }
}

struct DictationModelMenu: View {
    enum Kind { case transcription, polish }

    let models: TranscriptionModels
    let kind: Kind
    private var language: String { DictationLanguage.base(models.recommendationLanguage) }
    private var ranked: [LocalSpeechModel] { kind == .transcription ? models.rankedSpeechModels : models.polishModels }

    private var otherLanguages: String {
        switch models.dictation.language {
        case .chinese: L10n.text("英文 · 选择后切换语音输入语言", "English · switches dictation language")
        case .english: L10n.text("中文 · 选择后切换语音输入语言", "Chinese · switches dictation language")
        case .model: L10n.text("其他语言", "Other languages")
        }
    }

    var body: some View {
        let groups = LocalModelGroup.grouping(ranked)
        let recommended = groups.first { $0.preferred.supports(language) }
        let rest = groups.filter { $0.id != recommended?.id }
        if kind == .polish {
            option(.recommended, title: L10n.text("自动 · 优先使用 AI 订阅", "Automatic · Prefer AI subscription"))
            let providers = PolishProvider.allCases.filter { models.polishProviders[$0] != nil }
            if !providers.isEmpty {
                Section(L10n.text("AI 订阅", "AI subscription")) {
                    ForEach(providers, id: \.self) { provider in
                        if let name = models.polishProviderName(provider) {
                            option(provider == .codex ? .codex : .claude, title: "\(name) · \(provider.title)")
                        }
                    }
                }
            }
            group(groups.filter { $0.preferred.supports(language) }, title: L10n.text("本地模型", "Local models"))
        } else {
            Section(L10n.text("推荐", "Recommended")) {
                if let recommended { family(recommended) }
            }
        }
        let other = rest.filter { !$0.preferred.supports(language) }
        if kind == .transcription || !other.isEmpty {
            Menu(L10n.text("显示更多", "Show more")) {
                if kind == .transcription {
                    let name = AppPreferences.language().locale.localizedString(forLanguageCode: language) ?? language
                    group(
                        rest.filter { $0.preferred.supports(language) },
                        title: L10n.text("支持\(name)", "Supports \(name)"))
                }
                group(other, title: otherLanguages)
            }
        }
        if kind == .polish {
            Divider()
            option(.off, title: L10n.text("关闭润色", "Turn off polish"))
        }
    }

    @ViewBuilder
    private func group(_ entries: [LocalModelGroup], title: String) -> some View {
        if !entries.isEmpty {
            Section(title) { ForEach(entries) { family($0) } }
        }
    }

    @ViewBuilder
    private func family(_ group: LocalModelGroup) -> some View {
        if group.variants.count == 1 {
            local(group.preferred, title: group.preferred.variantName)
        } else {
            Menu(group.preferred.name) {
                ForEach(group.variants) { model in
                    let title =
                        model.isDefaultVariant
                        ? L10n.text("\(model.quantization) · 默认", "\(model.quantization) · Default")
                        : model.quantization
                    local(model, title: title)
                }
            }
        }
    }

    @ViewBuilder
    private func local(_ model: LocalSpeechModel, title: String) -> some View {
        let size = TranscriptionModelSettings.size(model.bytes)
        if models.needsDownload(model) {
            let action = L10n.text("下载并使用", "Download & use")
            Button {
                models.choose(model)
            } label: {
                Label("\(title) · \(action) (\(size))", systemImage: "arrow.down.circle")
            }
        } else {
            Toggle(
                isOn: Binding(
                    get: {
                        kind == .polish ? models.polishMode == .local(model.id) : models.isInUse(model)
                    }, set: { _ in models.use(model) })
            ) {
                Label(L10n.text("\(title) · 已安装 (\(size))", "\(title) · Installed (\(size))"), systemImage: "cpu")
            }
        }
    }

    private func option(_ value: PolishChoice, title: String) -> some View {
        Toggle(
            title,
            isOn: Binding(
                get: { models.polishMode == value },
                set: { _ in
                    models.setPolishMode(value)
                }))
    }
}

struct ModelInstallationProgress: View {
    let models: TranscriptionModels
    let catalog: [LocalSpeechModel]
    var showDetails = true
    @State private var discarding: LocalSpeechModel?

    var body: some View {
        if let id = models.busyID, let model = catalog.first(where: { $0.id == id }) {
            HStack(spacing: 10) {
                let stage = model.polish == nil ? L10n.text("语音识别", "Speech") : L10n.text("润色", "Polish")
                Text(showDetails ? model.variantName : stage).font(.caption).lineLimit(2)
                if let bytes = models.received, bytes < model.bytes {
                    ProgressView(value: Double(bytes), total: Double(model.bytes))
                    Text(TranscriptionModelSettings.size(bytes)).font(.caption).monospacedDigit()
                } else {
                    Spacer()
                    ProgressView().controlSize(.small)
                    Text(
                        models.isDiscardingDownload
                            ? L10n.text("正在清理…", "Discarding…") : L10n.text("正在校验…", "Verifying…")
                    ).font(.caption)
                }
                if !models.isDiscardingDownload {
                    Button(L10n.text("取消", "Cancel")) { models.cancel() }.buttonStyle(MainButtonStyle())
                }
            }.foregroundStyle(MainTheme.muted).padding(.horizontal, MainTheme.cardInset).padding(
                .bottom, MainTheme.rowInset)
        }
        let paused = catalog.filter { models.partialDownloadIDs.contains($0.id) && $0.id != models.busyID }
        if !paused.isEmpty && !showDetails {
            Text(L10n.text("在「高级…」中管理未完成的下载", "Manage incomplete downloads in Advanced."))
                .font(.caption).foregroundStyle(MainTheme.muted)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, MainTheme.cardInset).padding(.bottom, MainTheme.rowInset)
        } else if !paused.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.text("未完成的安装", "Incomplete installations")).font(.caption)
                ForEach(paused) { model in
                    HStack(spacing: 10) {
                        Text(model.variantName).font(.caption).lineLimit(2)
                        Spacer()
                        if model.isDownloadable {
                            Button(L10n.text("继续下载并使用", "Resume & use")) { models.install(model, use: true) }
                                .accessibilityLabel(
                                    L10n.text(
                                        "继续下载并使用 \(model.variantName)", "Resume download and use \(model.variantName)")
                                )
                                .accessibilityIdentifier("model.resume.\(model.id)")
                        }
                        Button(L10n.text("丢弃", "Discard")) { discarding = model }
                            .accessibilityLabel(
                                L10n.text(
                                    "丢弃 \(model.variantName) 的未完成安装",
                                    "Discard partial installation of \(model.variantName)")
                            )
                            .accessibilityIdentifier("model.discardPartial.\(model.id)")
                    }
                    .buttonStyle(MainButtonStyle())
                    .disabled(models.busyID != nil)
                }
            }
            .foregroundStyle(MainTheme.muted).padding(.horizontal, MainTheme.cardInset).padding(
                .bottom, MainTheme.rowInset
            )
            .alert(
                L10n.text("丢弃未完成的安装？", "Discard partial installation?"),
                isPresented: Binding(
                    get: { discarding != nil }, set: { if !$0 { discarding = nil } }), presenting: discarding
            ) { model in
                Button(L10n.text("丢弃", "Discard"), role: .destructive) { models.discardPartialDownload(model) }
                Button(L10n.text("取消", "Cancel"), role: .cancel) {}
            } message: { model in
                if model.isDownloadable {
                    Text(
                        L10n.text(
                            "将清理 \(model.variantName) 的临时文件。下次安装会从头开始。",
                            "This removes temporary files for \(model.variantName). The next installation will start over."
                        ))
                } else {
                    Text(
                        L10n.text(
                            "将清理 \(model.variantName) 的临时文件。此模型已停止提供下载。",
                            "This removes temporary files for \(model.variantName). This model is no longer available for download."
                        ))
                }
            }
        }
    }
}

struct ModelFileDeletion {
    let model: LocalSpeechModel
    let location: SpeechModelLibrary.Location
}

extension View {
    func confirmModelRemoval(models: TranscriptionModels, deletion: Binding<ModelFileDeletion?>) -> some View {
        alert(
            L10n.text("删除模型？", "Delete model?"),
            isPresented: Binding(
                get: { deletion.wrappedValue != nil }, set: { if !$0 { deletion.wrappedValue = nil } }),
            presenting: deletion.wrappedValue
        ) { item in
            Button(L10n.text("删除", "Delete"), role: .destructive) { models.remove(item.model, at: item.location) }
            Button(L10n.text("取消", "Cancel"), role: .cancel) {}
        } message: { item in
            let text =
                item.location.source == .openhoot
                ? L10n.text("模型文件将移到废纸篓。", "Its files will be moved to the Trash.")
                : L10n.text(
                    "这是共享模型。移到废纸篓后，使用这份文件的其他应用也会受影响。",
                    "These files are shared. Moving them to the Trash also affects other apps using this copy.")
            Text("\(item.model.variantName)\n\(text)\n\(item.location.directory.path(percentEncoded: false))")
        }
    }
}
