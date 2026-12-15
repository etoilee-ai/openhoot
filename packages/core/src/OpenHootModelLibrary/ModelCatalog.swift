import Foundation

/// Each family shares its runtime settings and benchmark. Every quantization has its own pinned files.
enum ModelCatalog {
    private struct Family: Decodable {
        let id, name, repository, revision, language: String
        let isDownloadable: Bool
        let languages: [String]
        let engine: LocalSpeechModel.Engine
        let itn: Bool
        let summary: String?
        let selectableLanguage: Bool?
        let streamingPresets: [StreamingPreset]?
        let defaultStreamingPreset: StreamingPreset?
        let polish: PolishRecipe?
    }

    private struct Variant: Decodable {
        let quant: String
        let revision: String?
        let files: [LocalSpeechModel.File]
    }

    private struct Assets: Decodable {
        let variants: [Variant]
        let benchmark: LocalSpeechModel.Benchmark?
    }

    private static let assetsByFamily = try! JSONDecoder().decode(
        [String: Assets].self, from: Data(PackageResources.variants_json))

    static func load(_ metadata: Data) -> [LocalSpeechModel] {
        let families = try! JSONDecoder().decode([Family].self, from: metadata)
        return families.flatMap { family in
            guard let assets = assetsByFamily[family.id], !assets.variants.isEmpty else {
                preconditionFailure("Missing bundled variants for \(family.id)")
            }
            return assets.variants.map { variant in
                LocalSpeechModel(
                    id: family.id + "-" + variant.quant.lowercased(), familyID: family.id, name: family.name,
                    quantization: variant.quant, summary: family.summary, languages: family.languages,
                    repository: family.repository, isDownloadable: family.isDownloadable,
                    revision: variant.revision ?? family.revision, engine: family.engine,
                    language: family.language, itn: family.itn, files: variant.files, benchmark: assets.benchmark,
                    selectableLanguage: family.selectableLanguage, streamingPresets: family.streamingPresets,
                    defaultStreamingPreset: family.defaultStreamingPreset, polish: family.polish)
            }.sorted(by: LocalModelGroup.preferredOrder)
        }
    }
}

/// A single entry in a picker or search result, containing only the variants matching that view.
package struct LocalModelGroup: Identifiable {
    package let id: String
    package let variants: [LocalSpeechModel]
    package var preferred: LocalSpeechModel { variants[0] }

    fileprivate static func preferredOrder(_ a: LocalSpeechModel, _ b: LocalSpeechModel) -> Bool {
        func rank(_ model: LocalSpeechModel) -> (Int, Int64, String) {
            let order =
                switch model.quantization {
                case "Q4_K_M": 0
                case "Q4_K": 1
                case "Q8_0": 2
                default: 3
                }
            return (order, model.bytes, model.id)
        }
        return rank(a) < rank(b)
    }

    package static func grouping(_ entries: [LocalSpeechModel]) -> [Self] {
        let groups = Dictionary(grouping: entries, by: \.familyID).mapValues { variants in
            Self(id: variants[0].familyID, variants: variants.sorted(by: preferredOrder))
        }
        // Keep the input ranking of the first-choice variants visible in this view.
        return entries.compactMap { model in
            guard let group = groups[model.familyID], group.preferred.id == model.id else { return nil }
            return group
        }
    }
}
