import OpenHootDesktop
import OpenHootInterface
import OpenHootModelLibrary
import SwiftUI

package struct TranscriptionModelSettings: View {
    let models: TranscriptionModels
    var onboarding = false
    @State private var advanced = false
    @State private var query = ""
    @State private var filter = TranscriptionModels.Filter.all
    @State private var browsedVariants: [String: String] = [:]
    @State private var deletion: ModelFileDeletion?
    @Environment(\.scenePhase) private var scenePhase

    nonisolated static var title: String { ShortcutPurpose.openHootInput.title }
    private static let allModels = LocalSpeechModel.catalog + LocalSpeechModel.polishCatalog

    var modelChoices: some View { DictationModelMenu(models: models, kind: .transcription) }

    package var body: some View {
        Group {
            if let file = models.dictationSettingsToRecover {
                VStack(alignment: .leading, spacing: MainTheme.controlGap) {
                    Text(models.dictationStatus).font(.headline)
                    Text(file.path(percentEncoded: false)).textSelection(.enabled)
                    if let error = models.dictationSettingsError {
                        Text(error).foregroundStyle(MainTheme.danger).textSelection(.enabled)
                    }
                    Button(L10n.text("重新读取设置", "Reload settings"), action: models.refresh)
                        .buttonStyle(MainButtonStyle())
                }.frame(maxWidth: .infinity, alignment: .leading).padding(MainTheme.cardInset).background(card)
            } else {
                settings
            }
        }
        .onAppear(perform: models.refresh)
        .onChange(of: scenePhase) { _, phase in if phase == .active { models.refresh() } }
        .confirmModelRemoval(models: models, deletion: $deletion)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(spacing: 0) {
                DictationLanguageRow(models: models, advanced: advanced)
                SettingsDivider()
                SettingsControlRow(models.selectionModeText, description: models.dictationStatus) {
                    if models.busyID == nil, let bytes = models.setupDownloadBytes {
                        let size = Self.size(bytes)
                        let action =
                            bytes > 0
                            ? L10n.text("下载（\(size)）", "Download (\(size))")
                            : L10n.text("使用已安装的模型", "Use installed models")
                        Button(action) { models.startSetup() }
                            .buttonStyle(MainButtonStyle(primary: true))
                            .accessibilityIdentifier(onboarding ? "onboarding.downloadModels" : "dictation.download")
                    }
                }
                ModelInstallationProgress(models: models, catalog: Self.allModels, showDetails: advanced)
                if let error = models.error { errorMessage(error) }
                SettingsDivider()
                HStack {
                    Button {
                        advanced.toggle()
                    } label: {
                        Label(
                            L10n.text("高级…", "Advanced…"), systemImage: advanced ? "chevron.down" : "chevron.right"
                        )
                        .font(.system(size: 13, weight: .medium))
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(advanced ? L10n.text("已展开", "Expanded") : L10n.text("已收起", "Collapsed"))
                    .accessibilityIdentifier("dictation.advanced")
                    Spacer()
                    if advanced {
                        Button(L10n.text("恢复自动选择", "Restore automatic")) { models.restoreAutomaticSelection() }
                            .buttonStyle(MainButtonStyle()).disabled(!models.isCustomSelection || models.busyID != nil)
                            .accessibilityIdentifier("dictation.restore")
                    }
                }.frame(minHeight: 56).padding(.horizontal, MainTheme.cardInset)
            }.background(card)
            if advanced {
                modelControls
                if !onboarding { catalog }
            }
        }
    }

    private func errorMessage(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(advanced ? error : L10n.text("模型设置遇到问题，请在「高级…」中查看详情。", "Check Advanced for model error details."))
                .font(.callout).foregroundStyle(MainTheme.danger).textSelection(.enabled)
            if advanced, let id = models.failedID, let model = Self.allModels.first(where: { $0.id == id }),
                models.busyID == nil
            {
                let action =
                    models.needsDownload(model)
                    ? L10n.text("重试下载", "Retry download") : L10n.text("重新校验", "Verify again")
                Button("\(action) · \(model.variantName) (\(Self.size(model.bytes)))") { models.retry(model) }
                    .buttonStyle(MainButtonStyle()).accessibilityIdentifier("onboarding.retryModel")
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, MainTheme.cardInset).padding(
            .bottom, MainTheme.rowInset)
    }

    private var modelControls: some View {
        VStack(spacing: 0) {
            let current = models.speechPickerModel
            let title = current?.variantName ?? models.selectionName
            let label = L10n.text("语音识别模型", "Speech model")
            SettingsControlRow(
                label,
                description: models.speechPickerDescription
            ) {
                MainMenuButton(title: title, width: SettingsLayout.modelMenuWidth) { modelChoices }
                    .help(title).accessibilityLabel(label).accessibilityIdentifier("dictation.speechModel")
                    .accessibilityValue(title).disabled(models.busyID != nil)
            }
            SettingsDivider()
            PolishModelRow(models: models, width: SettingsLayout.modelMenuWidth)
            if !onboarding {
                PolishModelSettings(models: models)
                performanceControls
            }
            if models.dictation.language == .model,
                let model = LocalSpeechModel.catalog.first(where: { $0.id == models.selectionID }),
                model.language != "auto", model.languages.count > 1
            {
                SettingsDivider()
                SettingsControlRow(
                    L10n.text("录音语言", "Spoken language"),
                    description: L10n.text("此模型需要指定录音语言", "This model needs a language hint")
                ) {
                    MainMenuPicker(
                        L10n.text("录音语言", "Spoken language"),
                        options: model.languages.map {
                            .init($0, AppPreferences.language().locale.localizedString(forIdentifier: $0) ?? $0)
                        },
                        selection: Binding(
                            get: { models.selectedLanguage ?? model.language },
                            set: { models.setLanguage($0, for: model) }), width: SettingsLayout.modelMenuWidth
                    )
                    .disabled(models.busyID != nil)
                }
            }
        }
        .background(card)
    }

    @ViewBuilder private var performanceControls: some View {
        SettingsDivider()
        SettingsControlRow(
            L10n.text("语音输入速度", "Dictation update rate"),
            description: L10n.text("调整语音输入草稿更新频率", "How often text updates as you speak")
        ) {
            MainMenuPicker(
                L10n.text("语音输入速度", "Dictation update rate"),
                options: LiveTextSpeed.allCases.map {
                    .init(
                        $0,
                        $0 == .finalOnly ? L10n.text("结束时语音输入", "On stop") : String(format: "%g×", $0.rawValue))
                },
                selection: Binding(
                    get: { models.dictation.liveTextSpeed },
                    set: { speed in models.setDictation { $0.liveTextSpeed = speed } }),
                width: SettingsLayout.modelMenuWidth)
        }
        SettingsDivider()
        let gpuTitle = L10n.text("GPU 加速", "GPU acceleration")
        SettingsControlRow(
            gpuTitle,
            description: models.allowsGPUAcceleration
                ? L10n.text("使用 Metal 加速本地语音输入", "Use Metal for local dictation")
                : L10n.text("本地语音输入使用 CPU", "Local dictation uses the CPU")
        ) {
            Toggle(
                gpuTitle,
                isOn: Binding(get: { models.gpuAccelerationEnabled }, set: { models.setGPUAcceleration($0) })
            )
            .labelsHidden().toggleStyle(MainSwitchStyle())
            .disabled(!models.allowsGPUAcceleration || models.busyID != nil)
            .accessibilityIdentifier("transcription.gpuAcceleration")
        }
    }

    private var catalog: some View {
        VStack(alignment: .leading, spacing: 0) {
            toolbar
            let matches = models.modelGroups(matching: query, filter: filter)
            let language = filter == .chinese ? "zh" : filter == .english ? "en" : models.recommendationLanguage
            let best = DictationLanguage.recommendedASR(for: language)
            let recommended = matches.first { group in group.variants.contains { $0.id == best } }
            if let recommended {
                modelGroup([recommended], title: L10n.text("推荐模型", "Recommended model"))
            }
            let rest = matches.filter { $0.id != recommended?.id }
            modelGroup(rest.filter(hasInstallation), title: L10n.text("这台 Mac 上", "On this Mac"))
            modelGroup(rest.filter { !hasInstallation($0) }, title: L10n.text("可安装", "Available to install"))
            if matches.isEmpty {
                VStack(spacing: 8) {
                    Text(L10n.text("没有符合条件的模型", "No matching models"))
                    Button(L10n.text("显示全部模型", "Show all models")) {
                        query = ""
                        filter = .all
                    }.buttonStyle(.link)
                }.frame(maxWidth: .infinity).padding(MainTheme.cardInset)
            }
        }.background(card)
    }

    private var card: some View {
        RoundedRectangle(cornerRadius: 12).fill(MainTheme.panel)
            .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(MainTheme.line) }
    }

    private var toolbar: some View {
        HStack(spacing: MainTheme.controlGap) {
            Image(systemName: "magnifyingglass").foregroundStyle(MainTheme.muted)
            TextField(L10n.text("搜索模型、语言或量化版本", "Search model, language or quantization"), text: $query).textFieldStyle(
                .plain)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain).accessibilityLabel(L10n.text("清除搜索", "Clear search"))
            }
            Button {
                models.refresh()
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.plain).help(L10n.text("重新扫描本机模型", "Rescan local models"))
            .accessibilityLabel(L10n.text("重新扫描本机模型", "Rescan local models"))
            MainMenuPicker(
                L10n.text("筛选模型", "Filter models"),
                options: [
                    .init(.all, L10n.text("全部模型", "All models")), .init(.chinese, L10n.text("支持中文", "Chinese")),
                    .init(.english, L10n.text("支持英语", "English")), .init(.installed, L10n.text("已安装", "Installed")),
                ], selection: $filter, width: 100)
        }.padding(.horizontal, MainTheme.cardInset).padding(.vertical, MainTheme.controlGap)
    }

    private func hasInstallation(_ group: LocalModelGroup) -> Bool {
        group.variants.contains { models.installed[$0.id] != nil }
    }

    private static let errorColumnWidth: CGFloat = 40
    private static let actionColumnWidth: CGFloat = 96

    @ViewBuilder
    private func modelGroup(_ entries: [LocalModelGroup], title: String) -> some View {
        if !entries.isEmpty {
            HStack(spacing: 8) {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                Text("EN").frame(width: Self.errorColumnWidth).help(
                    L10n.text("FLEURS 英文词错率", "FLEURS English word error rate"))
                Text("ZH").frame(width: Self.errorColumnWidth).help(
                    L10n.text("FLEURS 普通话字错率", "FLEURS Mandarin character error rate"))
                Text(L10n.text("速度", "Speed")).fixedSize().frame(width: 42)
                    .help(
                        L10n.text(
                            "10× 表示语音输入 30 秒音频约需 3 秒。",
                            "At 10×, transcribing 30 seconds of audio takes about 3 seconds."))
                Text(L10n.text("大小", "Size")).frame(width: 56, alignment: .trailing)
                Text(L10n.text("操作", "Actions")).frame(width: Self.actionColumnWidth, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .semibold)).foregroundStyle(MainTheme.muted)
            .padding(.horizontal, MainTheme.cardInset).padding(.vertical, 8).background(MainTheme.side.opacity(0.6))
            LazyVStack(spacing: 0) { ForEach(entries) { group in modelRow(group) } }
        }
    }

    private func modelRow(_ group: LocalModelGroup) -> some View {
        let model = models.displayedVariant(in: group, browsing: browsedVariants[group.id])
        let location = models.installed[model.id]
        let selected = models.isInUse(model)
        let pinned = models.isPinned(model)
        let subtitle = TranscriptionModelText.subtitle(for: model)
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(model.name).font(.system(size: 13, weight: .semibold)).lineLimit(3).help(model.name)
                        variantMenu(group, showing: model)
                    }
                    Text(subtitle).font(.caption).foregroundStyle(MainTheme.muted).lineLimit(2).help(subtitle)
                }.frame(maxWidth: .infinity, alignment: .leading)
                Self.errorRate(model, language: "en", error: model.benchmark?.englishWER)
                Self.errorRate(model, language: "zh", error: model.benchmark?.mandarinCER)
                Self.speed(model.benchmark)
                Text(Self.size(model.bytes)).monospacedDigit().font(.caption).foregroundStyle(MainTheme.muted)
                    .frame(width: 56, alignment: .trailing)
                HStack(spacing: 8) {
                    if models.busyID == model.id {
                        if models.received != nil {
                            Button(L10n.text("取消", "Cancel")) { models.cancel() }.buttonStyle(MainButtonStyle())
                        } else {
                            ProgressView().controlSize(.small)
                        }
                    } else {
                        if models.needsDownload(model) {
                            Button(location == nil ? L10n.text("下载", "Download") : L10n.text("修复", "Repair")) {
                                models.install(model)
                            }.buttonStyle(MainButtonStyle()).help(
                                L10n.text(
                                    "从 Hugging Face 下载 \(model.variantName)",
                                    "Download \(model.variantName) from Hugging Face"))
                        } else if selected {
                            Label(L10n.text("已选择", "Selected"), systemImage: "checkmark.circle.fill")
                                .font(.caption).fixedSize().foregroundStyle(MainTheme.accent)
                        } else {
                            Button(L10n.text("使用", "Use")) { models.use(model) }.buttonStyle(MainButtonStyle())
                        }
                        if let location {
                            Button {
                                deletion = ModelFileDeletion(model: model, location: location)
                            } label: {
                                Image(systemName: "trash").frame(width: 20, height: 26)
                            }.buttonStyle(.plain).foregroundStyle(MainTheme.muted).disabled(pinned)
                                .help(
                                    pinned
                                        ? L10n.text("请先切换使用的模型", "Select another model before deleting")
                                        : L10n.text("删除模型", "Delete model")
                                )
                                .accessibilityLabel(L10n.text("删除 \(model.variantName)", "Delete \(model.variantName)"))
                        }
                    }
                }.frame(width: Self.actionColumnWidth, alignment: .trailing)
                    .disabled(models.busyID != nil && models.busyID != model.id)
            }.padding(.horizontal, MainTheme.cardInset).padding(.vertical, MainTheme.controlGap)
            if models.busyID == model.id, let bytes = models.received {
                HStack(spacing: MainTheme.controlGap) {
                    ProgressView(value: Double(bytes), total: Double(model.bytes))
                    Text(
                        bytes < model.bytes
                            ? "\(Self.size(bytes)) / \(Self.size(model.bytes))" : L10n.text("正在校验…", "Verifying…")
                    )
                    .font(.caption).monospacedDigit().foregroundStyle(MainTheme.muted)
                }.padding(.horizontal, MainTheme.cardInset).padding(.bottom, MainTheme.controlGap)
            }
            Rectangle().fill(MainTheme.line).frame(height: 1)
        }
        .background(selected ? MainTheme.side : .clear)
        .accessibilityElement(children: .contain)
    }

    private func variantMenu(_ group: LocalModelGroup, showing current: LocalSpeechModel) -> some View {
        Menu {
            ForEach(group.variants) { variant in
                let size = Self.size(variant.bytes)
                let name =
                    variant.isDefaultVariant
                    ? L10n.text("\(variant.quantization) · 默认", "\(variant.quantization) · Default")
                    : variant.quantization
                let status = models.installed[variant.id] == nil ? "" : L10n.text(" · 已安装", " · Installed")
                Toggle(
                    "\(name) · \(size)\(status)",
                    isOn: Binding(
                        get: { current.id == variant.id }, set: { _ in browsedVariants[group.id] = variant.id }))
            }
        } label: {
            Text(current.quantization).font(.caption.monospaced())
        }
        .menuStyle(.borderlessButton).fixedSize()
        .disabled(group.variants.count == 1 || models.busyID != nil)
        .accessibilityLabel(L10n.text("量化版本", "Quantization")).accessibilityValue(current.quantization)
    }

    private static func errorRate(_ model: LocalSpeechModel, language: String, error: Double?) -> some View {
        let supported = model.supports(language)
        let label = errorLabel(error, supported: supported)
        let metric =
            language == "en"
            ? L10n.text("FLEURS 英文词错率", "FLEURS English word error rate")
            : L10n.text("FLEURS 普通话字错率", "FLEURS Mandarin character error rate")
        let detail: String
        if error != nil {
            detail = "Q8_0 · \(metric) \(label)"
        } else if supported {
            detail = L10n.text("Q8_0 · \(metric) 暂无测评", "Q8_0 · \(metric) unavailable")
        } else {
            detail = L10n.text("不支持该语言", "Language not supported")
        }
        return Text(label).font(.caption).monospacedDigit()
            .foregroundStyle(error == nil ? MainTheme.muted : MainTheme.text)
            .frame(width: errorColumnWidth).help(detail).accessibilityLabel(detail)
    }

    static func errorLabel(_ error: Double?, supported: Bool) -> String {
        error.map { String(format: "%.2f%%", $0) } ?? (supported ? "?" : "—")
    }

    private static func speed(_ benchmark: LocalSpeechModel.Benchmark?) -> some View {
        let detail = speedDetail(benchmark)
        return Text(speedLabel(benchmark?.accelerated)).font(.caption).monospacedDigit()
            .foregroundStyle(MainTheme.muted).frame(width: 42).help(detail).accessibilityLabel(detail)
    }

    static func speedDetail(_ benchmark: LocalSpeechModel.Benchmark?) -> String {
        guard let benchmark, benchmark.accelerated != nil || benchmark.cpu != nil else {
            return L10n.text("暂无速度数据", "Speed not measured")
        }
        let gpu = benchmark.accelerated.map { "Vulkan \($0)×" }
        let cpu = benchmark.cpu.map { "CPU \($0)×" }
        return ["Q8_0", "AMD Ryzen 7 PRO 4750U", gpu, cpu].compactMap { $0 }.joined(separator: " · ")
    }

    static func speedLabel(_ realtime: Double?) -> String {
        realtime.map { String(format: "%.1f×", $0) } ?? "?"
    }

    static func size(_ bytes: Int64) -> String {
        let value = Double(bytes)
        if bytes >= 1_000_000_000 { return String(format: "%.2f GB", value / 1_000_000_000) }
        if bytes >= 1_000_000 { return String(format: "%.1f MB", value / 1_000_000) }
        return String(format: "%.0f KB", value / 1_000)
    }
}
