import Foundation

/// How long History keeps dictations on this Mac. `forever` leaves removal to the person.
package enum RecordingRetention: String, CaseIterable, Sendable {
    case week, forever

    package var recordings: TimeInterval? { self == .week ? 7 * 24 * 60 * 60 : nil }
    /// The words outlast their recording.
    package var words: TimeInterval? { self == .week ? 30 * 24 * 60 * 60 : nil }
}

package enum AppPreferences {

    package static let dictationSystemAudioKey = "openhoot.dictationSystemAudio"
    package static let recordingRetentionKey = "openhoot.recordingRetention"

    package static func recordingRetention(in defaults: UserDefaults = .standard) -> RecordingRetention {
        defaults.string(forKey: recordingRetentionKey).flatMap(RecordingRetention.init) ?? .week
    }
    package static let detectCallsKey = "openhoot.detectCalls"

    package static func detectCalls(in defaults: UserDefaults = .standard) -> Bool {
        onboardingCompleted(in: defaults) && (defaults.object(forKey: detectCallsKey) as? Bool ?? true)
    }
    package static let microphoneKey = "openhoot.microphoneUID"
    package static let capsuleLiveTextKey = "openhoot.capsuleLiveTextAllFields"
    package static let speakingDisplayKey = "openhoot.speakingDisplay"

    package enum SpeakingDisplay: String, CaseIterable, Sendable {
        case voice, bottom
        case cursor = "inline"

        /// Only the all-fields switch opted into drafts in unverified and password fields.
        package init(choice: String?, liveText: Bool) {
            // The old "cursor" preview never authorized typing into another app.
            if let choice {
                self = Self(rawValue: choice) ?? .voice
            } else {
                self = liveText ? .bottom : .voice
            }
        }
    }

    package static var inlineDictationEnabled: Bool {
        UserDefaults.standard.string(forKey: speakingDisplayKey) == SpeakingDisplay.cursor.rawValue
    }

    /// Preferences are independent of the current Codex connection.
    package static let astraDictationReviewKey = "openhoot.astraDictationReview"
    private static let proofreadingDefaultsAppliedKey = "openhoot.proofreadingDefaultsApplied"
    /// Older versions offered separate choices. Preserve them across upgrades.
    package static let lunaDictationReviewKey = "openhoot.lunaDictationReview"
    package static let autoReplaceAstraKey = "openhoot.autoReplaceAstra"

    /// Apply the new defaults once per app domain, including installations that
    /// previously disabled proofreading. Later launches preserve the user’s setting.
    package static func applyProofreadingDefaults(in defaults: UserDefaults = .standard) {
        guard !defaults.bool(forKey: proofreadingDefaultsAppliedKey) else { return }
        if defaults.object(forKey: astraDictationReviewKey) == nil,
            defaults.object(forKey: lunaDictationReviewKey) == nil
        {
            defaults.set(true, forKey: lunaDictationReviewKey)
        }
        defaults.set(true, forKey: astraDictationReviewKey)
        defaults.set(true, forKey: proofreadingDefaultsAppliedKey)
    }

    package static func proofreadingEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: astraDictationReviewKey)
    }

    package static func setProofreading(_ enabled: Bool, in defaults: UserDefaults = .standard) {
        if enabled, defaults.object(forKey: lunaDictationReviewKey) == nil {
            defaults.set(true, forKey: lunaDictationReviewKey)
        }
        defaults.set(enabled, forKey: astraDictationReviewKey)
    }

    package static func mayReviewWithLuna(in defaults: UserDefaults = .standard) -> Bool {
        proofreadingEnabled(in: defaults) && defaults.bool(forKey: lunaDictationReviewKey)
    }

    /// DesktopLaunch verifies the packaged environment and bundle identity before capture.
    /// Preview includes visible context in Luna proofreading on every launch.
    package static func supportsVisibleContext(in bundle: Bundle = .main) -> Bool {
        bundle.object(forInfoDictionaryKey: "OpenHootEnvironment") as? String == "preview"
    }

    /// Explicit local Preview opt-in. The normal release keeps the text gate before audio.
    package static func parallelProofreadingRequested(in defaults: UserDefaults = .standard, bundle: Bundle = .main)
        -> Bool
    {
        supportsVisibleContext(in: bundle) && defaults.bool(forKey: "openhoot.parallelProofreading")
    }

    package static func mayExtractVisibleBody(in defaults: UserDefaults = .standard, bundle: Bundle = .main) -> Bool {
        supportsVisibleContext(in: bundle) && mayReviewWithLuna(in: defaults)
    }

    /// A local Preview trial. Never enable window sharing for ordinary launches.
    package static func mayReadFrontWindow(in defaults: UserDefaults = .standard, bundle: Bundle = .main) -> Bool {
        mayExtractVisibleBody(in: defaults, bundle: bundle) && defaults.bool(forKey: "openhoot.windowOCR")
    }

    package static func autoReplaceAstra(in defaults: UserDefaults = .standard) -> Bool {
        proofreadingEnabled(in: defaults)
            && (defaults.object(forKey: autoReplaceAstraKey) as? Bool ?? true)
    }

    package static func mayReviewWithAstra(
        sensitive: Bool, systemAudio: Bool, supported: Bool, defaults: UserDefaults = .standard
    ) -> Bool {
        !sensitive && !systemAudio && supported && proofreadingEnabled(in: defaults)
    }
    package static let languageKey = "openhoot.interfaceLanguage"
    package static let appIconKey = "openhoot.appIcon"
    package static let onboardingKey = "openhoot.onboardingCompleted"
    package static let onboardingStepKey = "openhoot.onboardingStep"
    package static let homeSetupDismissedKey = "openhoot.homeSetupDismissed"
    /// Legacy shared binding, preserved for upgrades. New bindings are saved independently.
    package static let captureShortcutKey = "openhoot.captureShortcut"
    package static let openHootInputShortcutKey = "openhoot.inputShortcut"
    package static let openHootTaskShortcutKey = "openhoot.taskShortcut"
    /// Home's numbers, counted on this Mac only and never uploaded (owner 2026-12-02).
    package static let openHootInputWordsKey = "openhoot.usage.inputWords"
    package static let openHootInputSecondsKey = "openhoot.usage.inputSeconds"

    package static func onboardingCompleted(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: onboardingKey)
    }

    package static func completeOnboarding(in defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: onboardingKey)
        defaults.removeObject(forKey: onboardingStepKey)
    }

    /// Store a zero-based index so existing values 1–3 still open the same pages.
    /// A missing value or index 0 opens the new language step.
    package static func onboardingStep(in defaults: UserDefaults = .standard) -> Int {
        let index = max(0, defaults.integer(forKey: onboardingStepKey))
        return index == Int.max ? index : index + 1
    }

    package static func saveOnboardingStep(_ step: Int, in defaults: UserDefaults = .standard) {
        defaults.set(max(1, step) - 1, forKey: onboardingStepKey)
    }

    package static func microphoneUID(in defaults: UserDefaults = .standard) -> String {
        defaults.string(forKey: microphoneKey) ?? ""
    }

    package static func language(in defaults: UserDefaults = .standard) -> AppLanguage {
        defaults.string(forKey: languageKey).flatMap(AppLanguage.init(rawValue:))
            ?? systemLanguage()
    }

    package static func appIcon(in defaults: UserDefaults = .standard) -> AppIconChoice {
        AppIconChoice(saved: defaults.string(forKey: appIconKey))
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
