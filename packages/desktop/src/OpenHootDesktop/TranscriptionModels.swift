import Foundation
import Observation
import OpenHootInterface
import OpenHootModelLibrary

/// Keeps downloads alive while navigating Settings.
@MainActor @Observable
package final class TranscriptionModels {
    package enum Filter: CaseIterable { case all, chinese, english, installed }

    @ObservationIgnored package var onUsage: UsageListener?
    package var onSelectionChanged: (() -> Void)?
    @ObservationIgnored package var onPolishChange: (@MainActor () -> Void)?
    package private(set) var polishProviders: [PolishProvider: String] = [:]
    private var preferredPolishProvider: PolishProvider?
    // The helper retains its local fallback. The desktop alone chooses a connected subscription.
    private static let polishRoutesKey = "openhoot.polishRoutes"
    private var polishRoutes: [String: String] = [:]
    @ObservationIgnored private var lastKnownGPUAcceleration = true
    private var selection: SpeechModelLibrary.Selection? {
        didSet {
            if let selection { lastKnownGPUAcceleration = selection.prefersGPUAcceleration }
        }
    }
    /// The local model in use. OpenHoot transcribes only on this Mac.
    package var selectionID: String? { selection?.model?.id }
    /// A fresh library has a default selection. A saved selection that could not be loaded needs an explicit choice.
    package var needsModelReselection: Bool { selection == nil }
    package private(set) var dictation = DictationSettings()
    /// A draft survives a change of interface language without affecting the running download.
    package var onboardingLanguage: DictationLanguage?
    package private(set) var installed: [String: SpeechModelLibrary.Location] = [:]
    package private(set) var partialDownloadIDs: Set<String> = []
    package var selectedLanguage: String? { selection?.model?.language }
    package var allowsGPUAcceleration: Bool { selection?.allowsGPUAcceleration == true }
    package var gpuAccelerationEnabled: Bool { selection?.gpuAccelerationEnabled == true }
    package private(set) var busyID: String?
    package private(set) var isDiscardingDownload = false
    package private(set) var received: Int64?
    private enum RetryAction: String { case setup, choose, download }
    private typealias ModelRequest = (id: String, action: RetryAction)
    private struct PendingDownload {
        let id: String
        var action: RetryAction
        var afterSpeech: ModelRequest?
        var replacementID: String?
        var followsSpeech = false

        var queuedPolish: ModelRequest? {
            guard let afterSpeech, afterSpeech.action != .setup,
                LocalSpeechModel.catalog.contains(where: { $0.id == id }),
                LocalSpeechModel.polishCatalog.contains(where: { $0.id == afterSpeech.id && $0.isDownloadable })
            else { return nil }
            return afterSpeech
        }

        var explicitPolish: ModelRequest? {
            if action != .setup, LocalSpeechModel.polishCatalog.contains(where: { $0.id == id && $0.isDownloadable }) {
                return (id, action)
            }
            return queuedPolish
        }

        func replacingSpeech(with id: String) -> PendingDownload {
            .init(id: id, action: .choose, afterSpeech: explicitPolish)
        }
    }
    /// The latest operation's error can be dismissed without making failed files usable again.
    private var failure: ModelRequest?
    package var failedID: String? { failure?.id }
    package private(set) var error: String?
    // An installation receipt identifies a file, but does not verify its checksum.
    private var verificationRevision = 0
    private var speechCheck: (id: String, token: UUID)?
    private var verified: [String: VerifiedModelFiles] = [:]
    private var rejections: [String: ModelVerificationSources] = [:]
    private let library: SpeechModelLibrary
    private let verifier = ModelFileVerifier()
    private let session: URLSession
    private var job: Task<Void, Never>?
    @ObservationIgnored private var setupAfterCancellation: LocalSpeechModel?
    @ObservationIgnored private var setupDefaults: UserDefaults?
    @ObservationIgnored private var usesTemporaryDownload = false
    @ObservationIgnored private var temporaryDownload: PendingDownload?
    private static let setupRequestedKey = "openhoot.onboardingModelsRequested"
    private static let setupDownloadKey = "openhoot.onboardingDownload"
    private enum ChineseUpgrade: String { case installing, resumeOnce, stopped }
    private static let chineseUpgradeKey = "openhoot.chineseQwen17Upgrade"
    @ObservationIgnored private var upgradingSpeech = false

    /// Keep the owned model and the action to repeat in one preference. Older setup downloads
    /// stored only a model ID. A picker action can change the intent for that same transfer.
    private var pendingDownload: PendingDownload? {
        get {
            if usesTemporaryDownload { return temporaryDownload }
            if let id = setupDefaults?.string(forKey: Self.setupDownloadKey) { return .init(id: id, action: .setup) }
            guard let saved = setupDefaults?.dictionary(forKey: Self.setupDownloadKey),
                let id = saved["id"] as? String, let raw = saved["action"] as? String,
                let action = RetryAction(rawValue: raw)
            else { return nil }
            var pending = PendingDownload(id: id, action: action)
            pending.replacementID = saved["replacement"] as? String
            pending.followsSpeech = saved["followsSpeech"] as? Bool == true
            if let polish = saved["polish"] as? String, let raw = saved["polishAction"] as? String,
                let action = RetryAction(rawValue: raw)
            {
                pending.afterSpeech = (polish, action)
            }
            return pending
        }
        set {
            if usesTemporaryDownload {
                temporaryDownload = newValue
                return
            }
            guard let newValue else {
                setupDefaults?.removeObject(forKey: Self.setupDownloadKey)
                return
            }
            var saved: [String: Any] = ["id": newValue.id, "action": newValue.action.rawValue]
            saved["replacement"] = newValue.replacementID
            if newValue.followsSpeech { saved["followsSpeech"] = true }
            if let polish = newValue.afterSpeech {
                saved["polish"] = polish.id
                saved["polishAction"] = polish.action.rawValue
            }
            setupDefaults?.set(saved, forKey: Self.setupDownloadKey)
        }
    }

    package convenience init(home: URL) { self.init(library: SpeechModelLibrary(home: home)) }

    package init(library: SpeechModelLibrary, session: URLSession? = nil) {
        self.library = library
        self.session = session ?? ModelDownload.session
        do { try library.registerPreviousInstallations() } catch { self.error = error.localizedDescription }
        refresh()
    }

    private static let chooseModelNotice = (
        message: AppText("所选语音模型不可用，请重新选择", "Your speech model is unavailable. Choose another."),
        action: AppText("选择模型", "Choose model")
    )

    private static let settingsRecoveryNotice = (
        message: AppText("无法读取语音输入设置，请检查或恢复设置文件", "Can't read dictation settings. Check or restore the settings file."),
        action: AppText("查看设置", "View settings")
    )

    // Keep preference failures separate from download and verification errors. A reset
    // marker makes selection() read the same file independently of dictationSettings().
    private var settingsReadError: String?
    package var dictationSettingsError: String? { settingsReadError ?? selection?.resetError }
    package var dictationSettingsToRecover: URL? { dictationSettingsError == nil ? nil : library.dictationURL }

    private static let verificationFailureNotice = (
        message: AppText("语音模型校验失败，请检查或更换模型", "Speech model verification failed. Check or change your model."),
        action: AppText("模型设置", "Model settings")
    )

    package var selectionName: String {
        if let model = selection?.model { return model.variantName }
        return needsModelReselection ? Self.chooseModelNotice.action.text : L10n.text("未安装", "Not installed")
    }

    package func refresh() {
        reloadInventory()
        recheckChangedSources()
    }

    private func reloadInventory(modelFilesChanged: Bool = false) {
        let previousSelection = selection
        let previousDictation = dictation
        let previousReadError = settingsReadError
        let previousInventory = installed
        let catalog = LocalSpeechModel.catalog + LocalSpeechModel.polishCatalog
        installed = library.installedLocations(for: catalog)
        for (id, sources) in verified where installed[id] == nil || sources.needsRecheck(in: library) {
            verified[id] = nil
            verificationRevision += 1
        }
        for id in rejections.keys where installed[id] == nil {
            // A disconnected cache may return with exactly the same corrupt files.
            rejections[id]?.markUnavailable()
            if previousInventory[id] != nil { clearDisplayedError(for: id) }
        }
        partialDownloadIDs = library.partialDownloadIDs
        do {
            dictation = try library.dictationSettings()
            settingsReadError = nil
        } catch {
            // Match the helper's in-memory defaults for raw speech. Never save them
            // or start a download on behalf of a language we could not read.
            dictation = DictationSettings()
            settingsReadError = error.localizedDescription
        }
        do {
            selection = try library.selection()
        } catch {
            selection = nil
            self.error = error.localizedDescription
        }
        if modelFilesChanged || previousSelection != selection || previousDictation != dictation
            || previousInventory != installed || previousReadError != settingsReadError
        {
            onSelectionChanged?()
        }
    }

    private func recheckChangedSources() {
        guard job == nil,
            let rejection = rejections.values.first(where: { isInstalled($0.model) && $0.needsRecheck(in: library) })
        else { return }
        // Keep capture blocked until the local verifier accepts a copy. Do not
        // activate another model or supply a network transfer on refresh.
        perform(rejection.model, operation: .recheck) {
            try await self.prepareFiles(for: rejection.model)
        }
    }

    private func clearDisplayedError(for id: String) {
        if failedID == id {
            failure = nil
            error = nil
        }
    }

    package struct SelectionCheck: Equatable {
        let language: DictationLanguage
        let speech, polish, busy: String?
        let hasSpeech, hasPolish: Bool
        let revision: Int
    }

    package var selectionCheckID: SelectionCheck {
        let speech = speechToCheck
        let polish = localPolishModel
        return SelectionCheck(
            language: dictation.language, speech: speech?.id, polish: polish?.id, busy: busyID,
            hasSpeech: speech.map(isInstalled) == true, hasPolish: polish.map(isInstalled) == true,
            revision: verificationRevision)
    }

    // Home can verify the existing recognizer while the replacement is staged separately.
    private var canCheckSelection: Bool {
        busyID == nil || (upgradingSpeech && busyID != speechToCheck?.id)
    }

    package func checkSelection() async {
        guard canCheckSelection else { return }
        reloadInventory()
        defer { if !Task.isCancelled { recheckChangedSources() } }
        // An absent optional polish model is a download choice, not a verification failure.
        let polish = localPolishModel.flatMap { isInstalled($0) ? $0 : nil }
        for model in [speechToCheck, polish].compactMap({ $0 }) {
            guard !Task.isCancelled, canCheckSelection else { return }
            do {
                if model.polish == nil {
                    try await verifyRecognizer(model)
                } else if verified[model.id] == nil {
                    try await prepareFiles(for: model, checking: selectionCheckID)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if failedID != model.id { failure = (model.id, .setup) }
                self.error = error.localizedDescription
                return
            }
        }
    }

    /// Try only installed alternatives, in the same order as the helper. Keep a
    /// broken pin selected for repair and leave the Voice Assistant choice alone.
    private func verifyRecognizer(_ first: LocalSpeechModel) async throws {
        var candidate = first
        var firstFailure: Error?
        let token = UUID()
        defer { if speechCheck?.token == token { speechCheck = nil } }
        while verified[candidate.id] == nil {
            speechCheck = (candidate.id, token)
            do {
                try await prepareFiles(for: candidate, checking: selectionCheckID)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                firstFailure = firstFailure ?? error
                guard rejections[candidate.id] != nil, let next = usableRecognizer else {
                    throw firstFailure ?? error
                }
                candidate = next
            }
        }
    }

    package var recommendationLanguage: String {
        dictation.language.code ?? selection?.model.flatMap { model in
            model.language == "auto" ? nil : model.language
        } ?? DictationLanguage.chinese.rawValue
    }

    package var rankedSpeechModels: [LocalSpeechModel] {
        let code = DictationLanguage.base(recommendationLanguage)
        let compatible = DictationLanguage.rankedASR(for: code)
        let other = DictationLanguage.benchmarkASR(for: code == "zh" ? "en" : "zh").filter { !$0.supports(code) }
        let ranked = compatible + other
        let ids = Set(ranked.map(\.id))
        return (ranked + LocalSpeechModel.catalog.filter { !ids.contains($0.id) }).filter(isAvailable)
    }

    private func isAvailable(_ model: LocalSpeechModel) -> Bool {
        model.isDownloadable || isInstalled(model)
    }

    private func isInstalled(_ model: LocalSpeechModel) -> Bool {
        installed[model.id] != nil
    }

    /// The picker also lists other languages. Only reuse a model that can serve the current one.
    private var installedSpeechCandidates: [LocalSpeechModel] {
        rankedSpeechModels.filter { model in
            isInstalled(model) && (dictation.language.code.map(model.supports) ?? true)
        }
    }

    private func isUsable(_ model: LocalSpeechModel) -> Bool {
        isInstalled(model) && rejections[model.id] == nil
    }

    private var usableRecognizer: LocalSpeechModel? {
        selection?.dictationRecognizer(
            for: dictation.language, installed: isInstalled, rejecting: Set(rejections.keys))
    }

    package var dictationRecognizer: LocalSpeechModel? {
        // Retain a repair target when every eligible installation has failed.
        usableRecognizer ?? selection?.dictationRecognizer(for: dictation.language, installed: isInstalled)
    }

    package var supportsSavedVocabulary: Bool {
        gpuAccelerationEnabled && usableRecognizer?.supportsSavedVocabulary == true
    }

    package var supportsAstraReview: Bool {
        gpuAccelerationEnabled && usableRecognizer?.supportsAstraReview == true
    }

    package var speechVerificationPending: Bool {
        guard let model = dictationRecognizer, isUsable(model) else { return false }
        return verified[model.id] == nil
    }

    /// The window check is separate from the model job. A polish transfer can
    /// delay that check without verifying any speech files.
    package var isVerifyingSpeech: Bool {
        guard let id = dictationRecognizer?.id else { return false }
        return speechCheck?.id == id || (busyID == id && received == nil)
    }

    /// The installed recognizer can fall back to a different model while a repair is staged.
    private var savedDictationModel: LocalSpeechModel? {
        guard let code = dictation.language.code, let id = selection?.dictationModels[code] else { return nil }
        return LocalSpeechModel.catalog.first { $0.id == id && $0.supports(code) }
    }

    private var speechToCheck: LocalSpeechModel? {
        if dictationSettingsToRecover != nil { return dictationRecognizer }
        if let model = dictationRecognizer ?? savedDictationModel { return model }
        guard dictation.lastAutomaticLanguage != dictation.language,
            let active = selection?.model, dictation.language.code.map(active.supports) ?? true
        else { return nil }
        return active
    }

    package func captureNotice(forDictation: Bool) -> (message: AppText, action: AppText)? {
        if forDictation, dictationSettingsToRecover != nil, usableRecognizer == nil {
            return Self.settingsRecoveryNotice
        }
        guard let selection else { return Self.chooseModelNotice }
        // Resolve the same model as the helper before checking it. Tasks use the saved selection.
        let model = forDictation ? dictationRecognizer : selection.model
        if let model, isInstalled(model) {
            return isUsable(model) ? nil : Self.verificationFailureNotice
        }
        return (
            AppText("先安装语音模型，OpenHoot 才能听懂你说的话", "Install a speech model so OpenHoot can understand you."),
            AppText("安装", "Install")
        )
    }

    /// Until activation, a compatible cache must not hide the current download or its retry action.
    private var initialSpeechRequest: LocalSpeechModel? {
        guard selectionID == nil, let id = busyID ?? (failure?.action == .setup ? failedID : nil),
            let model = missingSpeechRecommendation, model.id == id
        else { return nil }
        return model
    }

    package var speechPickerModel: LocalSpeechModel? {
        guard !needsModelReselection, dictationSettingsToRecover == nil else { return nil }
        if let model = initialSpeechRequest { return model }
        return speechToCheck ?? installedSpeechCandidates.first ?? rankedSpeechModels.first
    }

    private var speechVerificationDescription: String? {
        guard speechVerificationPending else { return nil }
        return isVerifyingSpeech
            ? L10n.text("正在校验语音模型…", "Verifying speech model…")
            : L10n.text("已选择模型，语音识别待校验", "Models selected. Speech verification pending.")
    }

    package var speechPickerDescription: String {
        if dictationSettingsToRecover != nil { return Self.settingsRecoveryNotice.message.text }
        if needsModelReselection { return Self.chooseModelNotice.message.text }
        guard let active = dictationRecognizer else {
            return L10n.text("下载语音模型即可开始语音输入", "Download a speech model to start dictating")
        }
        if !isUsable(active) { return Self.verificationFailureNotice.message.text }
        if let speechVerificationDescription { return speechVerificationDescription }
        if let code = dictation.language.code, selection?.dictationModels[code] == nil,
            let recommended = DictationLanguage.rankedASR(for: code).first, recommended.id != active.id
        {
            return L10n.text("推荐模型 · \(recommended.variantName)", "Recommended model · \(recommended.variantName)")
        }
        return L10n.text("下次录音时生效", "Applies to the next recording")
    }

    package var polishModels: [LocalSpeechModel] {
        let ranked = DictationSettings.rankedPolish(for: recommendationLanguage)
        return (ranked + LocalSpeechModel.polishCatalog.filter { !ranked.contains($0) }).filter(isAvailable)
    }

    /// A missing desktop override selects Automatic for new and existing installations,
    /// retaining any previously installed or pinned model as the local fallback.
    package var polishMode: PolishChoice {
        guard dictationSettingsError == nil, dictation.polish != .off else { return .off }
        switch polishRoutes[dictation.language.rawValue] {
        case "local": return dictation.polish
        case PolishProvider.codex.rawValue: return .codex
        case PolishProvider.claude.rawValue: return .claude
        default: return .recommended
        }
    }

    /// Show the effective route while disconnected without rewriting the user's choice.
    package var polishPriority: PolishPriority? {
        guard polishMode != .off else { return nil }
        return polishProvider == nil ? .speed : .quality
    }

    private var speedModel: LocalSpeechModel? {
        if let localPolishModel, isUsable(localPolishModel) { return localPolishModel }
        return DictationSettings.rankedPolish(for: recommendationLanguage).first(where: isUsable)
    }

    package var canChooseSpeed: Bool {
        dictationSettingsError == nil && speedModel != nil
    }

    package var canChooseQuality: Bool {
        dictationSettingsError == nil && !polishProviders.isEmpty
    }

    /// Pinning local polish is also meaningful during a temporary disconnect.
    /// Returning to quality preserves a chosen local model for offline fallback.
    package func choosePolishPriority(_ priority: PolishPriority) {
        guard busyID == nil, dictationSettingsError == nil else { return }
        switch priority {
        case .speed:
            guard let model = speedModel, polishMode != .local(model.id) else { return }
            setPolishMode(.local(model.id))
        case .quality:
            guard canChooseQuality, polishProvider == nil else { return }
            var choice = PolishChoice.recommended
            if let saved = polishRoutes[qualityProviderKey], let provider = PolishProvider(rawValue: saved),
                polishProviders[provider] != nil
            {
                choice = provider == .codex ? .codex : .claude
            }
            setDictation(route: choice) {
                if $0.polish == .off { $0.polish = .recommended }
            }
        }
    }

    private var qualityProviderKey: String { dictation.language.rawValue + ".quality" }

    package var polishProvider: PolishProvider? {
        switch polishMode {
        case .recommended:
            if let preferredPolishProvider, polishProviders[preferredPolishProvider] != nil {
                return preferredPolishProvider
            }
            return PolishProvider.allCases.first { polishProviders[$0] != nil }
        case .codex: return polishProviders[.codex] == nil ? nil : .codex
        case .claude: return polishProviders[.claude] == nil ? nil : .claude
        case .local, .off: return nil
        }
    }

    package func setPolishProviders(_ available: [PolishProvider: String], preferred: PolishProvider?) {
        let previous = polishProvider
        polishProviders = available
        preferredPolishProvider = preferred
        if previous != polishProvider { onPolishChange?() }
    }

    private func savePolishRoute(_ choice: PolishChoice) {
        let route: String? =
            switch choice {
            case .local: "local"
            case .codex: PolishProvider.codex.rawValue
            case .claude: PolishProvider.claude.rawValue
            case .recommended, .off: nil
            }
        // Keep an explicit subscription across a local interlude, never an automatic choice.
        let language = dictation.language.rawValue
        if route != "local" {
            polishRoutes[qualityProviderKey] = nil
        } else if let previous = polishRoutes[language], PolishProvider(rawValue: previous) != nil {
            polishRoutes[qualityProviderKey] = previous
        }
        polishRoutes[language] = route
        setupDefaults?.set(polishRoutes, forKey: Self.polishRoutesKey)
    }

    package var polishPickerModel: LocalSpeechModel? {
        polishProvider == nil ? localPolishModel : nil
    }

    package var hasLocalPolishFallback: Bool {
        localPolishModel.map(isUsable) == true
    }

    /// Keep the local choice available for Speed and offline dictation.
    private var localPolishModel: LocalSpeechModel? {
        guard dictationSettingsToRecover == nil else { return nil }
        switch dictation.polish {
        case .local(let id): return LocalSpeechModel.polishCatalog.first { $0.id == id }
        case .recommended:
            let ranked = DictationSettings.rankedPolish(for: recommendationLanguage).filter(isAvailable)
            return ranked.first { installed[$0.id] != nil } ?? ranked.first
        default: return nil
        }
    }

    package func polishProviderName(_ provider: PolishProvider) -> String? {
        guard let name = polishProviders[provider] else { return nil }
        if provider == .codex, AppPreferences.astraPolishRequested(), supportsAstraReview,
            AppPreferences.mayExtractVisibleBody()
        {
            return AstraWordReviewExchange.audioModelTitle
        }
        return name
    }

    package var polishName: String {
        if let provider = polishProvider, let title = polishProviderName(provider) {
            return polishMode == .recommended ? L10n.text("自动 · \(title)", "Auto · \(title)") : title
        }
        return switch dictation.polish {
        case .off, .codex, .claude: L10n.text("关闭", "Off")
        case .recommended where dictation.language == .model && selectedLanguage == "auto":
            L10n.text("按语言自动选择", "Auto by language")
        case .local, .recommended: polishPickerModel?.variantName ?? L10n.text("按语言自动选择", "Auto by language")
        }
    }

    package func isInUse(_ model: LocalSpeechModel) -> Bool {
        guard isUsable(model) else { return false }
        return model.polish == nil ? dictationRecognizer?.id == model.id : polishPickerModel?.id == model.id
    }

    package func isPinned(_ model: LocalSpeechModel) -> Bool {
        if model.polish != nil { return dictation.polish == .local(model.id) }
        return selectionID == model.id || dictationRecognizer?.id == model.id
    }

    package var isCustomSelection: Bool {
        dictation.language == .model || savedDictationModel != nil || polishMode != .recommended
            || (polishProvider == nil && dictation.polish != .recommended)
    }

    /// Picking a language always starts a new automatic pair, even on a return
    /// to a language that used to have manual overrides.
    package func selectDictationLanguage(_ language: DictationLanguage) {
        guard busyID == nil else { return }
        guard language != .model else {
            setDictation { $0.language = .model }
            return
        }
        if selectAutomaticModels(for: language), selectionID == nil { useInstalledModel() }
    }

    private var usingSystemDefault: Bool {
        selectionID == nil && !needsModelReselection && dictationSettingsToRecover == nil
            && !FileManager.default.fileExists(atPath: library.dictationURL.path)
    }

    /// Confirm only on Next. An unchanged choice keeps the transfer, its progress and any manual overrides.
    package func confirmOnboardingLanguage() -> Bool {
        guard let language = onboardingLanguage, language != dictation.language else {
            // The first successful installation normally saves this default. Keep the
            // confirmed language even if macOS changes before that download finishes.
            if usingSystemDefault {
                do { try library.saveDictation(dictation) } catch {
                    self.error = error.localizedDescription
                    return false
                }
            }
            onboardingLanguage = nil
            return true
        }
        guard let code = language.code, let speech = DictationLanguage.rankedASR(for: code).first,
            selectAutomaticModels(for: language)
        else { return false }
        onboardingLanguage = nil
        // An installed multilingual recognizer can already understand the new language.
        // Still prepare its recommended model before starting the new polish download.
        job?.cancel()
        setupAfterCancellation = nil
        installForSetup(speech, replacing: true)
        return true
    }

    private func selectAutomaticModels(for language: DictationLanguage) -> Bool {
        do {
            let (settings, selected) = try library.selectAutomaticModels(for: language)
            let changed = settings != dictation || selected != selection
            let oldMode = polishMode
            dictation = settings
            savePolishRoute(.recommended)
            if oldMode != polishMode { onPolishChange?() }
            settingsReadError = nil
            selection = selected
            failure = nil
            error = nil
            if let pending = pendingDownload { forgetDownload(pending.id) }
            if changed { onSelectionChanged?() }
            return true
        } catch {
            reloadInventory()
            if dictationSettingsError == nil { self.error = error.localizedDescription }
            return false
        }
    }

    package func restoreAutomaticSelection() {
        if dictation.language != .model {
            selectDictationLanguage(dictation.language)
            return
        }
        let hint = selectedLanguage.flatMap { DictationLanguage(rawValue: DictationLanguage.base($0)) }
        selectDictationLanguage(dictation.lastAutomaticLanguage ?? hint ?? .system(Locale.preferredLanguages))
    }

    /// Re-selecting the current mode also withdraws an unfinished request to pin a polish model.
    package func setPolishMode(_ mode: PolishChoice) {
        setDictation(route: mode) {
            switch mode {
            case .codex, .claude:
                if $0.polish == .off { $0.polish = .recommended }
            case .recommended, .off, .local: $0.polish = mode
            }
        }
    }

    package func setDictation(route: PolishChoice? = nil, _ edit: (inout DictationSettings) -> Void) {
        do {
            let previousLanguage = dictation.language
            let previousError = error
            let changed = try updateDictation(route: route, edit)
            // A polish-only edit never replaces a speech request, even while another
            // recognizer keeps dictation ready. Preserve its visible retry action too.
            func superseded(_ id: String) -> Bool {
                dictation.language != previousLanguage
                    || ((changed || route != nil) && LocalSpeechModel.polishCatalog.contains { $0.id == id })
            }
            if let failure {
                let stillRecommended = failure.action == .setup && !changed && dictation.polish == .recommended
                if superseded(failure.id) && !stillRecommended { self.failure = nil } else { error = previousError }
            }
            if let queued = pendingDownload?.afterSpeech, superseded(queued.id) { pendingDownload?.afterSpeech = nil }
            if let pending = pendingDownload, superseded(pending.id),
                pending.action != .setup || setupModel?.id != pending.id
            {
                forgetDownload(pending.id)
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    @discardableResult
    private func updateDictation(route: PolishChoice? = nil, _ edit: (inout DictationSettings) -> Void) throws -> Bool {
        let oldMode = polishMode
        var next = dictation
        edit(&next)
        try library.saveDictation(next)
        let changed = next.language != dictation.language || next.polish != dictation.polish
        dictation = next
        if let route { savePolishRoute(route) }
        if oldMode != polishMode { onPolishChange?() }
        error = nil
        if changed { onSelectionChanged?() }
        return changed
    }

    /// Localize the language names once per family. Every quantization shares those search terms.
    private static let searchText = Dictionary(
        uniqueKeysWithValues: LocalModelGroup.grouping(LocalSpeechModel.catalog).map { group in
            let model = group.preferred
            let chinese = Locale(identifier: "zh-Hans")
            let english = Locale(identifier: "en")
            let names = model.languages.flatMap { tag -> [String] in
                let code = String(tag.prefix(while: { $0 != "-" }))
                return [
                    tag, chinese.localizedString(forLanguageCode: code) ?? code,
                    english.localizedString(forLanguageCode: code) ?? code,
                ]
            }
            let aliases = model.supports("zh") ? ["普通话", "Mandarin"] : []
            return (group.id, ([model.name] + names + aliases).joined(separator: " "))
        })

    package func modelGroups(matching query: String, filter: Filter) -> [LocalModelGroup] {
        let words = query.split(whereSeparator: \.isWhitespace)
        let candidates =
            switch filter {
            case .chinese: DictationLanguage.rankedASR(for: "zh").filter(isAvailable)
            case .english: DictationLanguage.rankedASR(for: "en").filter(isAvailable)
            case .all, .installed: rankedSpeechModels
            }
        let matches = candidates.filter { model in
            if filter == .installed && installed[model.id] == nil { return false }
            return words.allSatisfy { word in
                model.id.localizedCaseInsensitiveContains(String(word))
                    || Self.searchText[model.familyID]?.localizedCaseInsensitiveContains(String(word)) == true
            }
        }
        return LocalModelGroup.grouping(matches)
    }

    package func displayedVariant(in group: LocalModelGroup, browsing id: String?) -> LocalSpeechModel {
        for choice in [busyID, id, dictationRecognizer?.id, selectionID].compactMap({ $0 }) {
            if let match = group.variants.first(where: { $0.id == choice }) { return match }
        }
        return group.variants.first { installed[$0.id] != nil } ?? group.preferred
    }

    package func setLanguage(_ language: String, for model: LocalSpeechModel) {
        guard busyID == nil, selectionID == model.id else { return }
        do { try select(model.withLanguage(language)) } catch { self.error = error.localizedDescription }
    }

    package func setGPUAcceleration(_ enabled: Bool) {
        guard busyID == nil, var next = selection, allowsGPUAcceleration else { return }
        next.prefersGPUAcceleration = enabled
        do { try save(next) } catch { self.error = error.localizedDescription }
    }

    private func select(_ model: LocalSpeechModel, for language: DictationLanguage? = nil) throws {
        let fallback = selection ?? .init(prefersGPUAcceleration: lastKnownGPUAcceleration)
        var next = try library.replacementSelection(for: model, fallback: fallback)
        if let code = language?.code { next.dictationModels[code] = model.id }
        try save(next)
    }

    private func save(_ next: SpeechModelLibrary.Selection) throws {
        try library.save(next)
        let changed = next != selection
        selection = next
        error = nil
        if changed { onSelectionChanged?() }
    }

    package func choose(_ model: LocalSpeechModel) {
        if needsDownload(model) { install(model, use: true) } else { use(model) }
    }

    package func needsDownload(_ model: LocalSpeechModel) -> Bool {
        model.isDownloadable && !isUsable(model)
    }

    /// The single setup action installs speech first, then only missing polish.
    /// An installed model without a selection needs activation but no transfer.
    package var setupDownloadBytes: Int64? {
        guard let first = setupModel else { return nil }
        if first.polish != nil { return first.bytes }
        let speechBytes = needsDownload(first) ? first.bytes : 0
        guard let polish = localPolishModel, needsDownload(polish) else { return speechBytes }
        return speechBytes + polish.bytes
    }

    package var subscriptionPolishDescription: String {
        L10n.text(
            "优先使用 AI 订阅润色，超时保留原文。",
            "Polish with your AI subscription when available. Keep the original text on timeout.")
    }

    package var dictationStatus: String {
        if dictationSettingsToRecover != nil { return Self.settingsRecoveryNotice.message.text }
        guard !needsModelReselection else { return Self.chooseModelNotice.message.text }
        guard let speech = dictationRecognizer, isUsable(speech) else {
            if let busyID, busyID == speechPickerModel?.id, !isDiscardingDownload {
                return L10n.text("已选择模型，正在准备语音输入…", "Models selected. Preparing dictation…")
            }
            if let model = speechToCheck, rejections[model.id] != nil {
                return Self.verificationFailureNotice.message.text
            }
            if let speech = speechPickerModel, isUsable(speech) {
                return L10n.text("语音模型已安装，等待启用", "Speech model installed, waiting for activation")
            }
            return L10n.text("已选择模型，下载后即可开始语音输入", "Models selected. Download to start dictating.")
        }
        if let speechVerificationDescription { return speechVerificationDescription }
        if dictation.polish == .off {
            return L10n.text("语音输入已就绪，润色已关闭", "Dictation ready. Polish is off.")
        }
        if polishProvider != nil { return subscriptionPolishDescription }
        if dictation.language == .model, selectedLanguage == "auto", dictation.polish == .recommended {
            return L10n.text("语音输入已就绪，按检测到的语言使用可用的润色模型", "Dictation ready. Polish depends on the detected language.")
        }
        guard let polish = polishPickerModel, isUsable(polish), verified[polish.id] != nil else {
            return L10n.text(
                "语音输入已就绪，润色就绪前保留原文", "Dictation ready. You'll get the original text until polish is ready.")
        }
        return L10n.text("语音输入和润色已就绪", "Dictation and polish ready")
    }

    /// Start once from the app, independently of how often SwiftUI rebuilds the practice steps.
    /// A cancelled or discarded download has no resume marker. Leave it for an explicit retry.
    package func prepareForLaunch(onboarding: Bool, defaults: UserDefaults = .standard) {
        guard setupDefaults == nil else { return }
        setupDefaults = defaults
        polishRoutes = defaults.dictionary(forKey: Self.polishRoutesKey) as? [String: String] ?? [:]
        // A launch argument masks reads but leaves writes pointed at the shared preferences.
        // Keep the request writable for this launch so completion can clear its resume marker.
        let arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        usesTemporaryDownload = arguments[Self.setupDownloadKey] != nil
        guard dictationSettingsToRecover == nil else { return }
        if dictation.legacyExternalPolish {
            do {
                try updateDictation(route: .recommended) { $0.polish = .recommended }
            } catch {
                self.error = error.localizedDescription
                return
            }
        }
        let first = onboarding && !defaults.bool(forKey: Self.setupRequestedKey)
        let resume = library.resumingDownload()
        // A switch can stop between publishing the shared marker and finalizing the
        // local request. Only recover an exact target recorded before the switch.
        if let pending = pendingDownload, let replacement = pending.replacementID {
            if replacement == resume, LocalSpeechModel.catalog.contains(where: { $0.id == replacement }) {
                pendingDownload = pending.replacingSpeech(with: replacement)
            } else {
                pendingDownload?.replacementID = nil
            }
        }
        if let queued = pendingDownload?.queuedPolish, queued.id == resume {
            pendingDownload = .init(id: queued.id, action: queued.action, followsSpeech: true)
        }
        let resumingSetup = resume != nil && pendingDownload?.id == resume
        if first, error == nil, !needsModelReselection { defaults.set(true, forKey: Self.setupRequestedKey) }
        // Before Next, macOS can change the default between launches. After Next,
        // resume the confirmed recommendation even if a multilingual fallback is installed.
        if resumingSetup, pendingDownload?.action == .setup, error == nil, !needsModelReselection,
            savedDictationModel == nil,
            let code = dictation.language.code, let speech = DictationLanguage.rankedASR(for: code).first,
            ((selectionID == nil || dictation.lastAutomaticLanguage == dictation.language) && speech.id == resume)
                || (onboarding && usingSystemDefault
                    && (resume == LocalSpeechModel.parakeetEnglishQ4 || resume == LocalSpeechModel.qwen17Q4))
        {
            installForSetup(speech, resuming: speech.id == resume, replacing: speech.id != resume)
            return
        }
        // Start the language recommendation before adopting a compatible cached
        // alternative. Keep explicit picker requests on their own path.
        let firstSpeech = first && resume == nil && partialDownloadIDs.isEmpty
        let continuingSpeech =
            dictation.language == .chinese && resumingSetup && pendingDownload?.action == .setup
            && (resume == LocalSpeechModel.qwen06Q4 || resume == LocalSpeechModel.qwen17Q4)
        if firstSpeech || continuingSpeech, selectionID == nil, error == nil, !needsModelReselection,
            let model = missingSpeechRecommendation
        {
            installForSetup(model, resuming: resume == model.id)
            return
        }
        // A picker request can outlive publication of its files. Resolve the exact ID, but
        // keep a polish request behind the same speech verification as automatic polish.
        let requested =
            resumingSetup && pendingDownload?.action != .setup
            ? (LocalSpeechModel.catalog + LocalSpeechModel.polishCatalog).first { $0.id == resume && isAvailable($0) }
            : nil
        let continueSetup: @MainActor () -> Void = { [weak self] in
            guard let self, self.error == nil, !self.needsModelReselection else { return }
            guard self.library.resumingDownload() == resume else { return }
            if let resume {
                // A marker left by an older app is not a request from this onboarding.
                guard resumingSetup else { return }
                guard let model = requested ?? self.setupModel, model.id == resume else {
                    self.forgetDownload(resume)
                    return
                }
                self.installForSetup(model, resuming: true)
            } else if first, self.partialDownloadIDs.isEmpty {
                self.startSetup()
            } else if !onboarding {
                self.upgradeChineseRecognizerIfNeeded(defaults: defaults)
            }
        }
        // A repair stages its replacement beside the damaged installation. The installer
        // verifies the existing copy before transferring any bytes, even after a relaunch.
        let candidate = selectionID == nil ? installedSpeechCandidates.first : speechToCheck
        let preferred = savedDictationModel
        let repair = requested ?? (preferred?.id == resume ? preferred : candidate)
        if resumingSetup, error == nil, !needsModelReselection, let repair, repair.polish == nil,
            repair.id == resume, repair.isDownloadable || requested != nil
        {
            installForSetup(repair, resuming: true)
        } else if selectionID == nil, candidate != nil {
            useInstalledModel(then: continueSetup)
        } else if onboarding || resumingSetup, let speech = dictationRecognizer {
            // An installation record identifies a file but cannot prove its contents are intact.
            perform(speech, operation: .recheck, then: continueSetup) {
                try await self.verifyRecognizer(speech)
            }
        } else {
            continueSetup()
        }
    }

    private var missingSpeechRecommendation: LocalSpeechModel? {
        guard let code = dictation.language.code, selection?.dictationModels[code] == nil,
            let model = DictationLanguage.rankedASR(for: code).first,
            model.isDownloadable, !isInstalled(model)
        else { return nil }
        return model
    }

    /// A background install, independent of first-run setup. Never write a
    /// selection: the next automatic dictation sees the verified installation, while
    /// an in-flight capture, a manual choice and the Voice Assistant keep their models.
    private func upgradeChineseRecognizerIfNeeded(defaults: UserDefaults) {
        let state = defaults.string(forKey: Self.chineseUpgradeKey).flatMap(ChineseUpgrade.init)
        guard job == nil, pendingDownload == nil, dictationSettingsError == nil,
            state != .stopped, dictation.language == .chinese, let model = missingSpeechRecommendation,
            model.id == LocalSpeechModel.qwen17Q4, usableRecognizer?.id == LocalSpeechModel.qwen06Q4,
            state != nil || !partialDownloadIDs.contains(model.id)
        else { return }
        // Quitting during a transfer keeps its progress. A lost connection gets one
        // more launch, while cancellation and permanent errors require manual retry.
        upgradingSpeech = true
        defaults.set((state ?? .installing).rawValue, forKey: Self.chineseUpgradeKey)
        perform(model, operation: .install, retry: .download) {
            var next = ChineseUpgrade.stopped
            defer {
                self.upgradingSpeech = false
                defaults.set(next.rawValue, forKey: Self.chineseUpgradeKey)
            }
            do {
                try await self.prepareFiles(for: model, installing: true)
            } catch let error as URLError
                where !Task.isCancelled && state != .resumeOnce
                && [.networkConnectionLost, .notConnectedToInternet, .timedOut].contains(error.code)
            {
                next = .resumeOnce
                throw error
            }
        }
    }

    private func stopAutomaticUpgrade(for id: String) {
        guard id == LocalSpeechModel.qwen17Q4 else { return }
        setupDefaults?.set(ChineseUpgrade.stopped.rawValue, forKey: Self.chineseUpgradeKey)
    }

    /// Keep a saved choice intact even if it becomes unavailable. Its replacement is up to the user.
    package var setupModel: LocalSpeechModel? {
        guard !needsModelReselection, dictationSettingsToRecover == nil else { return nil }
        if captureNotice(forDictation: true) == nil {
            guard let polish = localPolishModel, needsDownload(polish) else { return nil }
            return polish
        }
        // A failed manual choice has its own retry action in Advanced. The
        // combined download always follows the pair shown for this language.
        if let model = speechToCheck {
            guard failedID == model.id || rejections[model.id] != nil else { return nil }
            return model.isDownloadable ? model : nil
        }
        return initialSpeechRequest ?? installedSpeechCandidates.first(where: isUsable) ?? speechPickerModel
    }

    /// Home can explicitly retry after an interruption or put an existing model to use.
    package func startSetup() {
        guard let model = setupModel else { return }
        installForSetup(model)
    }

    /// A pending repair and an explicit picker choice can refer to the same file. Repeat the
    /// failed action even if a fallback recognizer now makes dictation ready.
    package func retry(_ model: LocalSpeechModel) {
        guard let failure, failure.id == model.id, job == nil else { return }
        if let pending = pendingDownload, pending.queuedPolish?.id == model.id {
            guard promoteQueuedPolish(pending) else { return }
            return installForSetup(model, resuming: true)
        }
        switch failure.action {
        case .setup: installForSetup(model)
        case .choose: choose(model)
        case .download: install(model)
        }
    }

    func installForSetup(_ model: LocalSpeechModel, resuming: Bool = false, replacing: Bool = false) {
        guard job == nil || replacing else { return }
        let next: @MainActor () -> Void = { [weak self] in
            // Activating speech can change the dictation language. Resolve polish only now.
            guard model.polish == nil, let self, let polish = self.setupModel, polish.polish != nil else { return }
            self.installForSetup(polish)
        }
        let repairing = model.polish == nil && (speechToCheck?.id == model.id || savedDictationModel?.id == model.id)
        if !resuming && repairing && !model.isDownloadable {
            return perform(model, operation: .recheck, then: next) { try await self.prepareFiles(for: model) }
        }
        guard replacing || resuming || (model.isDownloadable && (repairing || needsDownload(model))) else {
            return use(model, retry: .setup, then: next)
        }
        var action = RetryAction.setup
        if setupDefaults != nil {
            let pending = pendingDownload
            if resuming {
                guard let pending, pending.id == model.id else { return }
                // A direct picker choice may change languages. A choice carried over
                // from an earlier speech model must respect the new language.
                if pending.followsSpeech, model.polish != nil,
                    !model.supports(DictationLanguage.base(recommendationLanguage))
                {
                    clearDisplayedError(for: model.id)
                    forgetDownload(model.id)
                    return
                }
                action = pending.action
            }
            let previous = resuming ? model.id : library.resumingDownload()
            let canClaim = previous == nil || previous == pending?.id
            do {
                if canClaim, try library.saveResumingDownload(model.id, replacing: previous) {
                    var request = PendingDownload(
                        id: model.id, action: action, followsSpeech: resuming && pending?.followsSpeech == true)
                    if let pending, previous == pending.id, model.polish == nil {
                        // A failed launch check can put a speech repair ahead of an explicit
                        // polish request. Keep both through retries and further launches.
                        request.afterSpeech = pending.explicitPolish
                    }
                    pendingDownload = request
                } else if resuming {
                    pendingDownload = nil
                    clearDisplayedError(for: model.id)
                    return
                }
            } catch {
                failure = (model.id, action)
                self.error = error.localizedDescription
                return
            }
        }
        // Publish the new resume marker before returning to the UI, but wait for
        // the old job to release its staging lock and clear its progress.
        if replacing, job != nil {
            setupAfterCancellation = model
            return
        }
        if action != .setup {
            return install(model, use: action == .choose, retry: action, resuming: resuming, then: nil)
        }
        // Replacing the current dictation files must not change the Voice Assistant model
        // or pin a different language preference. New selections still need activation.
        install(model, use: model.polish == nil && !repairing, retry: .setup, resuming: resuming, then: next)
    }

    /// Retire the speech repair without losing the action behind it. Never overwrite a
    /// different transfer. On an I/O failure keep both requests available for Retry.
    private func promoteQueuedPolish(_ pending: PendingDownload) -> Bool {
        guard let queued = pending.queuedPolish else { return false }
        do {
            guard try library.saveResumingDownload(queued.id, replacing: pending.id) else {
                pendingDownload = nil
                clearDisplayedError(for: queued.id)
                return false
            }
            pendingDownload = .init(id: queued.id, action: queued.action, followsSpeech: true)
            return true
        } catch {
            failure = queued
            self.error = error.localizedDescription
            return false
        }
    }

    private func finishDownload(_ model: LocalSpeechModel, then next: (@MainActor () -> Void)?) {
        if model.polish == nil, let pending = pendingDownload {
            if pending.id == model.id, let queued = pending.queuedPolish,
                let polish = LocalSpeechModel.polishCatalog.first(where: { $0.id == queued.id })
            {
                guard promoteQueuedPolish(pending) else { return }
                return installForSetup(polish, resuming: true)
            }
            // Repair in Settings leaves the blocked polish request in place. Only
            // resume an automatic choice if it is still the missing recommendation.
            if speechToCheck?.id == model.id,
                let polish = LocalSpeechModel.polishCatalog.first(where: { $0.id == pending.id && $0.isDownloadable }),
                pending.action != .setup || setupModel?.id == polish.id
            {
                return installForSetup(polish, resuming: true)
            }
        }
        forgetDownload(model.id)
        if error == nil { next?() }
    }

    private func forgetDownload(_ id: String) {
        if pendingDownload?.afterSpeech?.id == id { pendingDownload?.afterSpeech = nil }
        guard pendingDownload?.id == id else { return }
        pendingDownload = nil
        do {
            try library.saveResumingDownload(nil, replacing: id)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Only an existing setup transfer can resume automatically. A different explicit choice
    /// supersedes the recommendation in its own category.
    private func recordManualAction(_ action: RetryAction, for model: LocalSpeechModel) -> Bool {
        guard action != .setup else { return true }
        stopAutomaticUpgrade(for: model.id)
        guard let pending = pendingDownload else { return true }
        let id = pending.id
        if id == model.id {
            if library.resumingDownload() == id { pendingDownload?.action = action }
            return true
        }
        if pendingDownload?.afterSpeech?.id == model.id {
            pendingDownload?.afterSpeech?.action = action
        } else if model.polish != nil, action == .choose {
            pendingDownload?.afterSpeech = nil
        }
        guard action == .choose else { return true }
        if model.polish == nil, pending.explicitPolish != nil {
            // Until verification succeeds the replacement owns the queue. Cancelling
            // it retires both requests, and a relaunch retries speech first.
            pendingDownload?.replacementID = model.id
            do {
                let claimed = try library.saveResumingDownload(model.id, replacing: id)
                pendingDownload = claimed ? pending.replacingSpeech(with: model.id) : nil
                return true
            } catch {
                pendingDownload = pending
                failure = (model.id, action)
                self.error = error.localizedDescription
                return false
            }
        }
        let catalog = model.polish == nil ? LocalSpeechModel.catalog : LocalSpeechModel.polishCatalog
        if catalog.contains(where: { $0.id == id }) { forgetDownload(id) }
        return true
    }

    private func activate(_ model: LocalSpeechModel, automatic: Bool) throws {
        // Setup must not turn a recommendation into an explicit language override.
        if automatic {
            if model.polish == nil, selectionID == nil { try select(model) }
            return
        }
        let language = dictation.language.adapted(to: model)
        if model.polish != nil {
            try updateDictation(route: .local(model.id)) {
                $0.language = language
                $0.polish = .local(model.id)
            }
        } else {
            let previous = dictation
            if language != previous.language || language == .model {
                // Persist a legacy model-default preference before replacing the model that supplied its language.
                try updateDictation { $0.language = language }
            }
            do { try select(model, for: language) } catch {
                if language != previous.language { try updateDictation { $0 = previous } }
                throw error
            }
        }
    }

    /// Track the files of each candidate separately from errors saving the user's selection.
    private func prepareFiles(
        for model: LocalSpeechModel, installing: Bool = false, checking: SelectionCheck? = nil
    ) async throws {
        let sources = ModelVerificationSources(model, in: library)
        do {
            if installing { try await installFiles(for: model) }
            let prepared = try await library.prepareFiles(for: model, using: verifier)
            try Task.checkCancellation()
            if let checking, checking != selectionCheckID { throw CancellationError() }
            verified[model.id] = try VerifiedModelFiles(model, in: library, identities: prepared.identities)
            installed[model.id] = prepared.location
            rejections[model.id] = nil
            clearDisplayedError(for: model.id)
        } catch {
            if let checking, checking != selectionCheckID { throw CancellationError() }
            if !Task.isCancelled, !(error is CancellationError), let sources {
                verified[model.id] = nil
                rejections[model.id] = sources
            }
            throw error
        }
    }

    /// Puts an installed model to use; `next` runs once it is, as `install`'s does.
    package func use(_ model: LocalSpeechModel, then next: (@MainActor () -> Void)? = nil) {
        use(model, retry: .choose, then: next)
    }

    private func use(_ model: LocalSpeechModel, retry: RetryAction, then next: (@MainActor () -> Void)?) {
        guard job == nil else { return }
        guard recordManualAction(retry, for: model) else { return }
        let finish: @MainActor () -> Void = { self.finishDownload(model, then: next) }
        perform(model, retry: retry, then: finish) {
            try await self.prepareFiles(for: model)
            try self.activate(model, automatic: retry == .setup)
        }
    }

    /// When no model is selected, verify the installed models in rank order and use the first
    /// valid one. If all fail, show the highest-ranked model's error. Leave unreadable settings intact.
    package func useInstalledModel(then next: (@MainActor () -> Void)? = nil) {
        guard busyID == nil, let selection, selection.model == nil, dictationSettingsToRecover == nil else { return }
        let candidates = installedSpeechCandidates
        guard let best = candidates.first else { return }
        perform(best, then: next) {
            var failure: Error?
            for model in candidates {
                self.busyID = model.id
                do {
                    try await self.prepareFiles(for: model)
                    try self.select(model)
                    return
                } catch {
                    if Task.isCancelled { throw error }
                    failure = failure ?? error
                }
            }
            if let failure { throw failure }
        }
    }

    /// Download missing components from the catalog. A second installation can start
    /// from the completion handler after the first model has been verified and selected.
    package func install(
        _ model: LocalSpeechModel, use: Bool = false, then next: (@MainActor () -> Void)? = nil
    ) {
        install(model, use: use, retry: use ? .choose : .download, then: next)
    }

    private func install(
        _ model: LocalSpeechModel, use: Bool, retry: RetryAction, resuming: Bool = false,
        then next: (@MainActor () -> Void)?
    ) {
        guard job == nil else { return }
        guard resuming || recordManualAction(retry, for: model) else { return }
        let installing = !resuming || model.isDownloadable
        let finish: @MainActor () -> Void = {
            guard !resuming || self.pendingDownload?.id == model.id else { return }
            self.finishDownload(model, then: next)
        }
        perform(model, operation: installing ? .install : .use, retry: retry, then: finish) {
            try await self.prepareFiles(for: model, installing: installing)
            // A resumed choice may have been superseded while the files were
            // verified. Only explicit picker actions are independent of the marker.
            if resuming {
                guard self.pendingDownload?.id == model.id else { return }
                guard try self.library.saveResumingDownload(model.id, replacing: model.id) else {
                    self.pendingDownload = nil
                    return
                }
            }
            if use {
                try self.activate(model, automatic: retry == .setup)
            } else if model.polish == nil, self.selection?.model == nil {
                try self.select(model)
            }
        }
    }

    private func installFiles(for model: LocalSpeechModel) async throws {
        let installer = ModelInstaller(library: library, verifier: verifier)
        let download = ModelDownload.transfer(for: model, session: session)
        try await installer.install(model, download: download) { [weak self] bytes in
            Task { @MainActor in
                guard let self, self.busyID == model.id, let received = self.received else { return }
                self.received = max(received, min(bytes, model.bytes))
            }
        }
    }

    package func remove(_ model: LocalSpeechModel, at location: SpeechModelLibrary.Location) {
        perform(model, operation: .cleanup) {
            try await self.library.remove(model, at: location, verifier: self.verifier)
        }
    }

    package func discardPartialDownload(_ model: LocalSpeechModel) {
        perform(model, operation: .cleanup) {
            self.stopAutomaticUpgrade(for: model.id)
            self.isDiscardingDownload = true
            defer { self.isDiscardingDownload = false }
            try await self.library.discardPartialDownload(for: model)
            // The library has already cleared the matching marker under the staging lock.
            if self.pendingDownload?.id == model.id { self.pendingDownload = nil }
            if self.pendingDownload?.afterSpeech?.id == model.id { self.pendingDownload?.afterSpeech = nil }
        }
    }

    private enum Operation { case use, install, cleanup, recheck }

    private func perform(
        _ model: LocalSpeechModel, operation: Operation = .use, retry: RetryAction = .setup,
        then next: (@MainActor () -> Void)? = nil,
        run: @escaping @MainActor () async throws -> Void
    ) {
        guard job == nil else { return }
        busyID = model.id
        received = operation == .install ? 0 : nil
        if operation != .recheck {
            error = nil
            failure = nil
        }
        let report = operation == .install ? onUsage : nil
        job = Task {
            var finished = false
            defer {
                busyID = nil
                received = nil
                job = nil
                reloadInventory(modelFilesChanged: finished && (operation == .install || operation == .recheck))
                report?(
                    .modelImport(
                        polish: model.polish != nil,
                        result: Task.isCancelled ? .cancelled : finished ? .success : .failed))
                // Start the next installation before observers see an idle state.
                if let replacement = setupAfterCancellation {
                    setupAfterCancellation = nil
                    installForSetup(replacement, resuming: pendingDownload?.id == replacement.id)
                } else if !Task.isCancelled {
                    if finished { next?() }
                    recheckChangedSources()
                }
            }
            do {
                try await run()
                finished = true
            } catch {
                guard !Task.isCancelled else { return }
                if operation == .recheck, self.error != nil, failedID != model.id { return }
                if operation != .recheck || failedID != model.id {
                    failure = operation == .cleanup ? nil : (model.id, retry)
                }
                self.error = error.localizedDescription
            }
        }
    }

    package func cancel() {
        if let replacement = setupAfterCancellation {
            setupAfterCancellation = nil
            forgetDownload(replacement.id)
            return
        }
        if let busyID {
            if received != nil { stopAutomaticUpgrade(for: busyID) }
            // Cancelling the speech check also cancels the polish transfer waiting on that check.
            if received == nil, busyID == dictationRecognizer?.id, let pending = pendingDownload?.id {
                forgetDownload(pending)
            } else {
                forgetDownload(busyID)
            }
        }
        job?.cancel()
    }
}
