import Foundation
import Observation
import OpenHootInterface

/// Home's usage numbers for dictation (owner 2026-12-02):
/// the words typed or copied and the time spent saying them, added up on this Mac from this
/// version on. The tally keeps no words; 语音记录 keeps them on this Mac (`OpenHootInputHistory`).
/// Neither is uploaded or synced.
@MainActor
@Observable
package final class OpenHootInputTally {
    /// Typing speed the saved time is estimated against: words, or Chinese characters, a minute.
    package static let typingPerMinute = 40.0

    package private(set) var words: Int
    package private(set) var seconds: Double
    @ObservationIgnored package var onUsage: UsageListener?
    @ObservationIgnored private let defaults: UserDefaults

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        words = defaults.integer(forKey: AppPreferences.openHootInputWordsKey)
        seconds = defaults.double(forKey: AppPreferences.openHootInputSecondsKey)
    }

    /// Only the first outcome counts, even when a late callback follows a timeout.
    @MainActor
    package final class Attempt {
        private var onUsage: UsageListener?
        fileprivate init(onUsage: @escaping UsageListener) {
            self.onUsage = onUsage
        }

        package func finish(
            _ outcome: UsageEvent.DictationOutcome, recognitionMS: Int? = nil, polishMS: Int? = nil,
            polishFailed: Bool = false
        ) {
            guard let onUsage else { return }
            self.onUsage = nil
            onUsage(.dictation(outcome, recognitionMS: recognitionMS, polishMS: polishMS, polishFailed: polishFailed))
        }
    }

    package func beginAttempt() -> Attempt? { onUsage.map(Attempt.init) }

    /// Text that was typed where the person types or put on the clipboard, and how long they spoke.
    package func record(_ text: String, spoken: TimeInterval) {
        let count = Self.count(text)
        guard count > 0 else { return }
        words += count
        seconds += max(0, spoken)
        defaults.set(words, forKey: AppPreferences.openHootInputWordsKey)
        defaults.set(seconds, forKey: AppPreferences.openHootInputSecondsKey)
    }

    /// Typing the same words at `typingPerMinute`, less the time spent saying them; never below 0.
    package var savedMinutes: Int {
        max(0, Int((Double(words) / Self.typingPerMinute - seconds / 60).rounded()))
    }

    /// Chinese, Japanese and Korean count by character, other languages by word; punctuation and
    /// spaces do not count.
    nonisolated package static func count(_ text: String) -> Int {
        let counts = counts(text)
        return counts.characters + counts.words
    }

    /// The two parts of `count`, which people type at different speeds.
    nonisolated package static func counts(_ text: String) -> (characters: Int, words: Int) {
        var characters = 0
        var words = 0
        var inWord = false
        for scalar in text.unicodeScalars {
            if ideographic(scalar) {
                characters += 1
                inWord = false
            } else if CharacterSet.alphanumerics.contains(scalar) {
                if !inWord { words += 1 }
                inWord = true
            } else if inWord, "'’-".unicodeScalars.contains(scalar) {
                // "don't" and "e-mail" stay one word.
                continue
            } else {
                inWord = false
            }
        }
        return (characters, words)
    }

    nonisolated static func ideographic(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF, 0x3400...0x4DBF, 0x4E00...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF,
            0x20000...0x3134F:
            true
        default: false
        }
    }
}
