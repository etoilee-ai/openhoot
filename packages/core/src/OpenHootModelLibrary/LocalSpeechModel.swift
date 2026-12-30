import Foundation

/// An installable GGUF variant. The exact ID follows the weights through download, selection and capture.
package struct LocalSpeechModel: Identifiable, Equatable, Sendable {
    package enum Engine: String, Decodable, Sendable { case transcribeCpp, llamaCpp }

    package struct File: Decodable, Equatable, Sendable {
        package enum Role: String, Decodable, Sendable { case model }
        package let role: Role
        package let name: String
        package let bytes: Int64
        let sha256: String
    }

    /// The model's published Q8_0 reference: FLEURS errors and Ryzen 4750U real-time factors.
    package struct Benchmark: Decodable, Equatable, Sendable {
        package let englishWER: Double?
        package let mandarinCER: Double?
        package let accelerated: Double?
        package let cpu: Double?
    }

    package let id: String
    package let familyID: String
    package let name: String
    package let quantization: String
    package var variantName: String { "\(name) (\(quantization))" }
    package private(set) var summary: String?
    package let languages: [String]
    /// The original Hub repository identifies existing local cache entries.
    let repository: String
    package let isDownloadable: Bool
    package let revision: String
    package let engine: Engine
    package private(set) var language: String
    package let itn: Bool
    package let files: [File]
    package let benchmark: Benchmark?
    package private(set) var selectableLanguage: Bool?
    package private(set) var streamingPresets: [StreamingPreset]?
    package private(set) var defaultStreamingPreset: StreamingPreset?
    package private(set) var polish: PolishRecipe?
    package var bytes: Int64 { files.reduce(0) { $0 + $1.bytes } }

    package func supports(_ language: String) -> Bool {
        languages.contains { $0.split(separator: "-").first == Substring(language) }
    }

    package func withLanguage(_ code: String) throws -> Self {
        guard selectableLanguage ?? (language != "auto"), languages.contains(code) else {
            throw ModelFileError("Unsupported language '\(code)' for \(name).")
        }
        var model = self
        model.language = code
        return model
    }

    package static let catalog = ModelCatalog.load(Data(PackageResources.models_json))
    package static let polishCatalog = ModelCatalog.load(Data(PackageResources.polish_json))
    private static let defaultIDs = Set(LocalModelGroup.grouping(catalog + polishCatalog).map { $0.preferred.id })
    package var isDefaultVariant: Bool { Self.defaultIDs.contains(id) }

    package static let qwen06Q4 = "qwen3-asr-0.6b-gguf-q4_k_m"
    package static let qwen17Q4 = "qwen3-asr-1.7b-gguf-q4_k_m"
    package static let parakeetEnglishQ4 = "parakeet-unified-en-0.6b-gguf-q4_k_m"

    package static let whisperSmallEnglishQ4 = "whisper-small.en-gguf-q4_k_m"

    /// Saved spellings are a local decoder feature, independent of token confidence.
    package var supportsSavedVocabulary: Bool {
        #if arch(arm64)
            switch (id, language) {
            case (Self.qwen17Q4, "zh"), (Self.qwen17Q4, "auto"), (Self.qwen17Q4, "en"),
                (Self.qwen06Q4, "en"), (Self.parakeetEnglishQ4, "en"), (Self.whisperSmallEnglishQ4, "en"):
                true
            default: false
            }
        #else
            false
        #endif
    }

    /// Match the decoder, weights and language used to measure the operating point.
    package struct ReviewProfile: Sendable, Equatable {
        package enum Source: Sendable { case qwen, tokenConfidence }
        package let source: Source
        /// Nil preserves the original Chinese and automatic-language decision.
        package let threshold: Double?
    }

    package var reviewProfile: ReviewProfile? {
        #if arch(arm64)
            switch (id, language) {
            case (Self.qwen06Q4, "zh"), (Self.qwen06Q4, "auto"), (Self.qwen17Q4, "zh"), (Self.qwen17Q4, "auto"):
                ReviewProfile(source: .qwen, threshold: nil)
            case (Self.qwen06Q4, "en"):
                ReviewProfile(source: .qwen, threshold: 0.092)
            case (Self.qwen17Q4, "en"):
                ReviewProfile(source: .qwen, threshold: 0.095)
            case (Self.parakeetEnglishQ4, "en"):
                ReviewProfile(source: .tokenConfidence, threshold: 0.132)
            default: nil
            }
        #else
            nil
        #endif
    }

    package var supportsAstraReview: Bool { reviewProfile != nil }
}
