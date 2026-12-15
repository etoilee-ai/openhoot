import Foundation
import OpenHootInterface
import OpenHootModelLibrary

enum TranscriptionModelText {
    static func subtitle(for model: LocalSpeechModel, language: AppLanguage = AppPreferences.language()) -> String {
        if let summary = model.summary {
            if let copy = summaries[summary] { return copy.text(in: language) }
            if language == .english { return summary }
        }

        var seen = Set<String>()
        let codes = model.languages.map { String($0.prefix { $0 != "-" }) }.filter { seen.insert($0).inserted }
        let examples = codes.count <= 5 ? codes : ["en", "zh"].filter(seen.contains)
        let names = examples.map { language.locale.localizedString(forLanguageCode: $0) ?? $0 }
            .formatted(.list(type: .and).locale(language.locale))
        if examples.count == codes.count { return names }
        return L10n.text(
            "\(codes.count) 种语言，包括\(names)", "\(codes.count) languages including \(names)", language: language)
    }

    // Key the short UI copy by the source description so a revised catalog entry can't reuse a stale translation.
    static let summaries: [String: AppText] = [
        "Best for Chinese, Cantonese, and Asian languages with English":
            .init("中文推荐 · 普通话和粤语", "Recommended for Mandarin and Cantonese"),
        "Good for Mandarin, English, Japanese":
            .init("适合普通话、英语和日语", "Mandarin, English and Japanese"),
        "Top accuracy across languages. Best on Apple Silicon or a GPU":
            .init("中英文准确率更高", "Higher accuracy for English and Chinese"),
        "Best for Japanese, good at Thai, Indonesian, Malay":
            .init("擅长日语，也适合泰语、印尼语和马来语", "Strong in Japanese, Thai, Indonesian and Malay"),
        "Consistently strong in many languages, best for Greek and Polish":
            .init("擅长希腊语和波兰语语音输入", "Especially accurate in Greek and Polish"),
        "Most accurate multilingual model in 14 languages. Best with a GPU":
            .init("自动识别中英文等 14 种语言", "Auto-detects 14 languages including English and Chinese"),
        "Fast, accurate dictation in 14 languages on any hardware":
            .init("轻量语音输入模型，可自动识别 14 种语言", "Compact dictation model with automatic detection across 14 languages"),
        "Instant Mandarin, Japanese, Korean on any machine. Weak Cantonese":
            .init("普通话、日语和韩语语音输入快，粤语识别较弱", "Fast in Mandarin, Japanese and Korean. Less accurate in Cantonese."),
        "Accurate in many languages. Slow without a GPU":
            .init("适合多语言语音输入，使用 GPU 更快", "Accurate across languages, faster with a GPU"),
        "Broadest language support, but may run a bit slow":
            .init("支持多种语言，语音输入速度较慢", "Wide language coverage with slower dictation"),
        "Most languages at usable accuracy. Best on Apple Silicon or a GPU.":
            .init("支持多种语言，适合 Apple 芯片或 GPU", "Wide language coverage, best on Apple silicon or a GPU"),
        "Taiwan Mandarin with English mixed in. Traditional script, no punctuation":
            .init(
                "适合台湾普通话夹英语，输出无标点的繁体中文", "Taiwan Mandarin mixed with English. Outputs unpunctuated Traditional Chinese."
            ),
        "Fast and accurate transcription in many European languages":
            .init("擅长快速语音输入多种欧洲语言", "Fast, accurate dictation in many European languages"),
        "Multilingual, very accurate in Italian and Spanish. Best on Apple Silicon or discrete GPUs":
            .init("擅长意大利语和西班牙语语音输入", "Especially accurate in Italian and Spanish"),
        "Wide language support in a relatively small model.":
            .init("体积较小，支持多种语言", "Compact model with wide language coverage"),
        "Tiny, fast, and runs well on any hardware":
            .init("体积小，语音输入快", "Small model, fast dictation"),
        "Most accurate small model for European languages":
            .init("擅长欧洲语言的小型模型", "Compact model for European languages"),
        "Very accurate English. Slow without a GPU.":
            .init("擅长英语语音输入，使用 GPU 更快", "Accurate English dictation, faster with a GPU"),
        "Best for Arabic and Arabic/English speakers":
            .init("适合阿拉伯语和阿英混合语音", "Arabic speech and mixed Arabic–English dictation"),
        "Accurate with translation support. Best on Apple Silicon or a GPU.":
            .init("支持语音输入和翻译，适合 Apple 芯片或 GPU", "Dictation and translation on Apple silicon or a GPU"),
        "Accurate with translation support. Best with GPU":
            .init("语音输入准确，适合使用 GPU", "Accurate dictation, best with a GPU"),
        "Extremely fast English transcription, best on GPU":
            .init("快速英语语音输入，适合使用 GPU", "Fast English dictation, best with a GPU"),
        "For clinicians dictating notes. Poor on general speech":
            .init("适合口述临床笔记", "Designed for dictating clinical notes"),
        "For overlapping speakers in meetings, not for solo dictation":
            .init("适合会议中多人同时发言", "Designed for overlapping speech in meetings"),
        "Excellent English only model, runs on any hardware":
            .init("专注英语语音输入，对硬件要求低", "English dictation with modest hardware requirements"),
        "Fast and accurate, great overall multilingual pick":
            .init("多语言语音输入，兼顾速度和准确率", "Fast, accurate multilingual dictation"),
        "Tiny English model, virtually instant even on CPU":
            .init("轻量英语模型，使用 CPU 也很快", "Compact English model with fast CPU dictation"),
        "Best accuracy across 25 European languages":
            .init("擅长 25 种欧洲语言的语音输入", "Accurate dictation across 25 European languages"),
        "Best all-around choice for English dictation":
            .init("适合日常英语语音输入", "Suited to everyday English dictation"),
    ]
}
