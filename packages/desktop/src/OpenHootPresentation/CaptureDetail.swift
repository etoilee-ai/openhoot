import Foundation
import OpenHootContracts
import OpenHootInterface

extension CaptureDetail {
    /// The Home transcript only exists during its capture. Stored quotes remain readable afterwards.
    package func liveSource(_ source: SentenceRef?, capturing: Bool) -> SentenceRef? {
        guard capturing, let source, captureID == source.meetingID,
            sentences.contains(where: { $0.n == source.n })
        else { return nil }
        return source
    }

    package var hasTranscript: Bool { !sentences.isEmpty || !tail.isEmpty }
    package var includesSystemSpeech: Bool {
        sentences.contains(where: \.isSystemSpeech) || tail.contains(where: \.isSystemSpeech)
    }

    package var text: String { text(in: AppPreferences.language()) }
    package func text(in language: AppLanguage) -> String {
        TranscriptSentence.transcriptText(sentences + tail, in: language)
    }
}

extension TranscriptSentence {
    fileprivate var isSystemSpeech: Bool { DictationSourceLabel.isSystemSpeech(speaker: speaker, text: text) }
    fileprivate static func transcriptText(_ sentences: [Self], in language: AppLanguage) -> String {
        let includesSystemSpeech = sentences.contains(where: \.isSystemSpeech)
        return sentences.filter { $0.text.contains { !$0.isWhitespace } }.map {
            $0.labeledText(in: language, includesSystemSpeech: includesSystemSpeech)
        }.joined(separator: "\n\n")
    }
    package var labeledText: String { labeledText(in: AppPreferences.language()) }
    package func speakerLabel(in language: AppLanguage = AppPreferences.language(), includesSystemSpeech: Bool = false)
        -> String?
    {
        let label = SpeakerLabel.text(speaker, language: language)
        if label == DictationSourceLabel.system && !isSystemSpeech { return nil }
        return DictationSourceLabel.visible(label, includesSystemSpeech: includesSystemSpeech)
    }
    package func labeledText(in language: AppLanguage, includesSystemSpeech: Bool = false) -> String {
        guard let label = speakerLabel(in: language, includesSystemSpeech: includesSystemSpeech) else { return text }
        let separator =
            label == DictationSourceLabel.microphone || label == DictationSourceLabel.system
            ? ": " : L10n.text("：", ": ", language: language)
        return label + separator + text
    }
}
