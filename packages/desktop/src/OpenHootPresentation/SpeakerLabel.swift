import Foundation
import OpenHootInterface

/// Source labels pass through as recorded. Older transcripts may have numbered speakers or no label.
package enum SpeakerLabel {
    package static func text(_ speaker: String?, language: AppLanguage = AppPreferences.language())
        -> String?
    {
        guard let speaker = speaker?.trimmingCharacters(in: .whitespacesAndNewlines),
            !speaker.isEmpty, speaker != "Unknown speaker", speaker != "说话人未识别"
        else { return nil }
        let number = speaker.dropFirst()
        if speaker.first == "S", !number.isEmpty, number.allSatisfy(\.isNumber) {
            return L10n.text("说话人\(number)", "Speaker \(number)", language: language)
        }
        return speaker
    }
}
