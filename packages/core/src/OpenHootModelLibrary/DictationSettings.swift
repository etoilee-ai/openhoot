import Foundation

package enum DictationLanguage: String, Codable, CaseIterable, Sendable {
    case chinese = "zh"
    case english = "en"
    case model

    package var code: String? { self == .model ? nil : rawValue }

    /// Before the person picks one (owner 2026-12-07): Chinese when macOS prefers Chinese, else
    /// English, the same rule as the interface language.
    package static func system(_ preferred: [String]) -> Self {
        preferred.first.map(base) == "zh" ? .chinese : .english
    }

    package static func base(_ tag: String) -> String {
        String(tag.prefix { $0 != "-" && $0 != "_" }).lowercased()
    }

    package static func recommendedASR(for code: String) -> String? {
        switch base(code) {
        case "zh": LocalSpeechModel.qwen17Q4
        case "en": LocalSpeechModel.parakeetEnglishQ4
        default: nil
        }
    }

    package static func rankedASR(for code: String) -> [LocalSpeechModel] {
        let sorted = benchmarkASR(for: code)
        guard let id = recommendedASR(for: code), let recommended = sorted.first(where: { $0.id == id }) else {
            return sorted
        }
        return [recommended] + sorted.filter { $0.id != id }
    }

    package static func benchmarkASR(for code: String) -> [LocalSpeechModel] {
        switch base(code) {
        case "zh": chineseModels
        case "en": englishModels
        case let language: sortedASR(for: language)
        }
    }

    private static let chineseModels = sortedASR(for: "zh")
    private static let englishModels = sortedASR(for: "en")

    private static func sortedASR(for language: String) -> [LocalSpeechModel] {
        let compatible = LocalSpeechModel.catalog.filter { $0.supports(language) }
        func rank(_ model: LocalSpeechModel) -> (Double, Double, Int64, String) {
            let bench = model.benchmark
            let error = language == "zh" ? bench?.mandarinCER : language == "en" ? bench?.englishWER : nil
            return (error ?? .infinity, -(bench?.accelerated ?? 0), model.bytes, model.id)
        }
        return LocalModelGroup.grouping(compatible)
            .sorted { rank($0.preferred) < rank($1.preferred) }
            .flatMap(\.variants)
    }

    /// Selecting a model exclusive to the other language also selects that dictation language.
    package func adapted(to model: LocalSpeechModel) -> Self {
        guard let code, !model.supports(code) else { return self }
        return Self.allCases.first { $0.code.map(model.supports) == true } ?? .model
    }

    /// Both Settings and the capture resolve the saved choice, language default and installed alternatives in this order.
    package func recognizer(
        active: LocalSpeechModel?, preferredID: String? = nil,
        installed: (LocalSpeechModel) -> Bool
    ) -> LocalSpeechModel? {
        guard let active else { return nil }
        guard let code else { return installed(active) ? active : nil }
        let ranked = Self.rankedASR(for: code)
        let preferred = ranked.first { $0.id == preferredID && installed($0) }
        var recommended = ranked.first.flatMap { installed($0) ? $0 : nil }
        // Keep the previous Chinese default ahead of the Voice Assistant's model
        // until the replacement is installed and verified. Explicit pins still win.
        if self == .chinese, recommended == nil {
            recommended = ranked.first { $0.id == LocalSpeechModel.qwen06Q4 && installed($0) }
        }
        let model =
            preferred ?? recommended ?? (active.supports(code) && installed(active) ? active : nil)
            ?? ranked.first(where: installed)
        guard let model, model.selectableLanguage == true else { return model }
        let hint =
            Self.base(active.language) == code && model.id == active.id
            ? active.language
            : model.languages.first { Self.base($0) == code }
        return hint.flatMap { try? model.withLanguage($0) } ?? model
    }
}

package struct PolishRecipe: Decodable, Equatable, Sendable {
    package let system: String
    package let prefix: String
    package let chunkCharacters: Int
    package let allowsCustomPrompt: Bool

    /// Fine-tuned normalizers require the system message and user prefix they were trained with.
    package func prompt(overridingWith custom: PolishPrompt?) throws -> PolishPrompt {
        if allowsCustomPrompt, let custom {
            try custom.validate()
            return custom
        }
        return PolishPrompt(system: system, prefix: prefix)
    }
}

package struct PolishPrompt: Codable, Equatable, Sendable {
    package var system: String
    package var prefix: String

    package init(system: String, prefix: String) {
        self.system = system
        self.prefix = prefix
    }
    package func validate() throws {
        guard !system.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            system.utf8.count + prefix.utf8.count <= 4096
        else {
            throw ModelFileError(
                "Enter a system prompt. The prompt and prefix together can use up to 4,096 UTF-8 bytes.")
        }
    }
}

package enum PolishChoice: Codable, Hashable, Sendable {
    case recommended, off
    case local(String)
    case codex, claude
}

package struct DictationSettings: Codable, Equatable, Sendable {
    package var language = DictationLanguage.chinese
    // Older libraries offered to repair the global speech model when offline.
    // An explicit language choice should instead offer the catalog recommendation.
    package var lastAutomaticLanguage: DictationLanguage?
    var speechResetID: UUID?
    package var liveTextSpeed = LiveTextSpeed.standard
    private var choices: [String: PolishChoice] = [:]
    package var prompts: [String: PolishPrompt] = [:]
    package init() {}

    /// The old external choices were stored but treated as Off by the helper.
    /// The desktop can distinguish them from an intentional opt-out on upgrade.
    package var legacyExternalPolish: Bool {
        switch choices[language.rawValue] {
        case .codex, .claude: true
        default: false
        }
    }

    package var polish: PolishChoice {
        get {
            // Preserve old preferences on disk. External polish choices always yield the raw transcript.
            switch choices[language.rawValue] {
            case .codex, .claude: .off
            case let choice?: choice
            case nil: .recommended
            }
        }
        set { choices[language.rawValue] = newValue }
    }

    mutating func forget(_ model: LocalSpeechModel) -> Bool {
        guard choices.values.contains(.local(model.id)) else { return false }
        choices = choices.filter { $0.value != .local(model.id) }
        return true
    }

    package static func rankedPolish(for language: String) -> [LocalSpeechModel] {
        let code = DictationLanguage.base(language)
        let compatible = LocalSpeechModel.polishCatalog.filter { $0.supports(code) }
        let first = code == "zh" ? "utter-polish-0.6b-q8_0" : "s1-mini-q4_k_m"
        return compatible.filter { $0.id == first } + compatible.filter { $0.id != first }
    }
}
