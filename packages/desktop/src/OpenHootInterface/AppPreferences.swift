import Foundation

package enum AppPreferences {

    /// One explicit development launch. The limit is an absolute key usage
    /// ceiling in USD. Never put an API key in launch arguments or defaults.
    package static let skydiveOpenRouterLimit: Double? = {
        #if DEBUG
            guard Bundle.main.bundleIdentifier == "ai.adastralab.openhoot.dev",
                let raw = ProcessInfo.processInfo.environment["OPENHOOT_SKYDIVE_OPENROUTER_USAGE_CEILING"],
                let limit = Double(raw), limit.isFinite, limit > 0
            else { return nil }
            return limit
        #else
            return nil
        #endif
    }()

    package static let dictationSystemAudioKey = "openhoot.dictationSystemAudio"
    package static let microphoneKey = "openhoot.microphoneUID"
    package static let capsuleLiveTextKey = "openhoot.capsuleLiveTextAllFields"
    package static let languageKey = "openhoot.interfaceLanguage"
    package static let onboardingKey = "openhoot.onboardingCompleted"
    package static let onboardingStepKey = "openhoot.onboardingStep"
    /// Legacy shared binding, preserved for upgrades. New bindings are saved independently.
    package static let captureShortcutKey = "openhoot.captureShortcut"
    package static let openHootInputShortcutKey = "openhoot.inputShortcut"
    package static let openHootTaskShortcutKey = "openhoot.taskShortcut"
    package static let skydiveEnabledKey = "openhoot.skydive.enabled"
    package static let skydiveShortcutKey = "openhoot.skydive.shortcut"
    /// Older installations could enable listening without consenting to Codex.
    package static let skydiveCodexKey = "openhoot.skydive.codexFallback"
    package static let skydiveCodexObserverKey = "openhoot.skydive.codexObserver"
    package static let skydiveCodexSpeculationKey = "openhoot.skydive.codexSpeculation"
    package static let skydiveCodexPreviewKey = "openhoot.skydive.codexPreview"
    /// Legacy settings are read only to preserve earlier local setups and preview opt-outs.
    package static let skydiveCodexFallbackVisionKey = "openhoot.skydive.codexFallbackVision"
    package static let skydiveCodexVisionKey = "openhoot.skydive.codexVision"
    package static let skydiveScreenshotsKey = "openhoot.skydive.screenshotsEnabled"
    package static let skydiveLiveWindowKey = "openhoot.skydive.liveWindow"
    package static let skydiveShareNativeWindowKey = "openhoot.skydive.shareNativeWindow"
    package static let skydiveSaveChatsKey = "openhoot.skydive.saveChats"
    package static let skydiveCodexModelKey = "openhoot.skydive.codexModel"
    package static let skydiveMemoryKey = "openhoot.skydive.memory"
    package static let skydivePreferredFastKey = "openhoot.skydive.preferredFast"
    package static let skydiveCodexFastKey = "openhoot.skydive.codexFast"
    package static let skydiveCodexEffortKey = "openhoot.skydive.codexEffort"
    package static let deferredScreenRecordingKey = "openhoot.onboardingDeferredScreenRecording"
    /// Home's numbers, counted on this Mac only and never uploaded (owner 2026-12-02).
    package static let openHootInputWordsKey = "openhoot.usage.inputWords"
    package static let openHootInputSecondsKey = "openhoot.usage.inputSeconds"

    package static func skydiveEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: skydiveEnabledKey) && defaults.object(forKey: skydiveCodexKey) as? Bool == true
    }

    package static func skydiveCodexPreviewsEnabled(in defaults: UserDefaults) -> Bool {
        if let saved = defaults.object(forKey: skydiveCodexPreviewKey) { return saved as? Bool ?? false }
        // A previous opt-out in either mode takes precedence until the user chooses again.
        return [skydiveCodexVisionKey, skydiveCodexFallbackVisionKey].allSatisfy { key in
            guard let saved = defaults.object(forKey: key) else { return true }
            return saved as? Bool ?? false
        }
    }

    /// The screenshot switch also gates live foreground window frames.
    package static func skydiveScreenshotsEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: skydiveScreenshotsKey) as? Bool ?? true
    }

    package static func onboardingCompleted(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: onboardingKey)
    }

    package static func completeOnboarding(in defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: onboardingKey)
        defaults.removeObject(forKey: onboardingStepKey)
        defaults.removeObject(forKey: deferredScreenRecordingKey)
    }

    package static func onboardingStep(in defaults: UserDefaults = .standard) -> Int {
        max(1, defaults.integer(forKey: onboardingStepKey))
    }

    package static func saveOnboardingStep(
        _ step: Int, deferredScreenRecording: Bool = false, in defaults: UserDefaults = .standard
    ) {
        defaults.set(deferredScreenRecording, forKey: deferredScreenRecordingKey)
        defaults.set(step, forKey: onboardingStepKey)
    }

    package static func microphoneUID(in defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: microphoneKey) ?? ""
    }

    package static func language(in defaults: UserDefaults = .standard) -> AppLanguage {
        defaults.string(forKey: languageKey).flatMap(AppLanguage.init(rawValue:))
            ?? systemLanguage()
    }

    /// The language before the person chooses one: Chinese when macOS prefers Chinese, else English.
    package static func systemLanguage(preferred: [String] = Locale.preferredLanguages)
        -> AppLanguage
    {
        preferred.first?.lowercased().hasPrefix("zh") == true ? .chinese : .english
    }

    /// Honor the preference older builds saved when deciding whether to open a stored HTML page.
    package static let resultPagesKey = "openhoot.resultPagesEnabled"
    package static let resultPagesDefault = true

    package static func resultPagesEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: resultPagesKey) as? Bool ?? resultPagesDefault
    }

    /// The size the user last dragged any result page to; every page opens at it afterwards.
    package static let resultWindowWidthKey = "openhoot.resultWindowWidth"
    package static let resultWindowHeightKey = "openhoot.resultWindowHeight"

    /// A missing, non-numeric or non-positive value leaves that dimension at its default.
    package static func resultWindowSize(in defaults: UserDefaults = .standard) -> ResultWindowSize {
        func dimension(_ key: String) -> CGFloat? {
            guard let value = defaults.object(forKey: key) as? Double, value.isFinite, value > 0
            else { return nil }
            return CGFloat(value)
        }
        return ResultWindowSize(
            width: dimension(resultWindowWidthKey), height: dimension(resultWindowHeightKey))
    }

    package static func saveResultWindowSize(
        _ size: ResultWindowSize, in defaults: UserDefaults = .standard
    ) {
        for (key, value) in [
            (resultWindowWidthKey, size.width), (resultWindowHeightKey, size.height),
        ] {
            if let value {
                defaults.set(Double(value), forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
    }
}

/// A user-chosen result page size. No height means only the width was dragged, so the height
/// keeps following the page content; no width keeps the default width.
package struct ResultWindowSize: Equatable, Sendable {
    package var width: CGFloat?
    package var height: CGFloat?
    package init(width: CGFloat? = nil, height: CGFloat? = nil) {
        self.width = width
        self.height = height
    }
}

package enum AppLanguage: String, CaseIterable, Identifiable {
    case chinese = "zh-Hans"
    case english = "en"

    package var id: Self { self }
    package var name: String { self == .chinese ? "简体中文" : "English" }
    package var locale: Locale { Locale(identifier: rawValue) }
}

/// App-owned interface text only. Received transcripts and task results are not translated; core
/// problems that carry a code render through `CoreProblemText`, others as the core wrote them.
package enum L10n {
    package static func text(
        _ chinese: String, _ english: String, language: AppLanguage = AppPreferences.language()
    ) -> String {
        language == .chinese ? chinese : english
    }
}

/// Retained notices resolve at display time, so switching languages also updates existing messages.
package struct AppText: Equatable, Sendable, ExpressibleByStringLiteral {
    package let chinese: String
    package let english: String

    package init(_ chinese: String, _ english: String) {
        self.chinese = chinese
        self.english = english
    }

    package init(verbatim: String) { self.init(verbatim, verbatim) }
    package init(stringLiteral value: String) { self.init(verbatim: value) }
    package init(error: Error) {
        self =
            (error as? any AppTextError)?.message ?? AppText(verbatim: error.localizedDescription)
    }

    package var text: String { text(in: AppPreferences.language()) }
    package func text(in language: AppLanguage) -> String {
        language == .chinese ? chinese : english
    }
}

package protocol AppTextError: Error {
    var message: AppText { get }
}
