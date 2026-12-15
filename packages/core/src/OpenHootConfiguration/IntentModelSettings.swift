import Foundation
import OpenHootContracts
import OpenHootSupport

extension ExecutorsSnapshot.ID {
    package var efforts: [String] {
        switch self {
        case .codex: ["default", "none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
        case .claude: ["default", "low", "medium", "high", "max"]
        }
    }
}

/// The Mac app writes this selection atomically. A capture snapshots it before receiving speech.
package struct IntentModelSettings: Codable, Equatable, Sendable {
    package typealias Source = ExecutorsSnapshot.ID

    package struct Options: Codable, Equatable, Sendable {
        /// "default" follows the local CLI's model choice. Effort and Fast are independent.
        package var model = "default"
        package var effort = "low"
        package var fast = true
    }

    package var source = Source.codex
    package var codex = Options()
    package var claude = Options()

    package init() {}

    private enum CodingKeys: String, CodingKey { case source, codex, claude }

    /// Only overrides are saved. Earlier files with explicit model IDs keep their selections.
    private struct Stored: Codable {
        var model: String?
        var effort: String?
        var fast: Bool?
    }

    package init(from decoder: any Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        let source = try box.decode(String.self, forKey: .source)
        // The retired cloud service no longer has an account. Read its saved choice as the default.
        if source != "cloud" {
            guard let known = Source(rawValue: source) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .source, in: box, debugDescription: "Unknown intent model source.")
            }
            self.source = known
        }
        codex = Self.options(try box.decodeIfPresent(Stored.self, forKey: .codex))
        claude = Self.options(try box.decodeIfPresent(Stored.self, forKey: .claude))
    }

    package func encode(to encoder: any Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(source.rawValue, forKey: .source)
        try box.encode(Self.stored(codex), forKey: .codex)
        try box.encode(Self.stored(claude), forKey: .claude)
    }

    private static func options(_ stored: Stored?) -> Options {
        let base = Options()
        return Options(
            model: stored?.model ?? base.model, effort: stored?.effort ?? base.effort,
            fast: stored?.fast ?? base.fast)
    }

    private static func stored(_ options: Options) -> Stored {
        let base = Options()
        return Stored(
            model: options.model == base.model ? nil : options.model,
            effort: options.effort == base.effort ? nil : options.effort,
            fast: options.fast == base.fast ? nil : options.fast)
    }

    package var options: Options {
        switch source {
        case .codex: codex
        case .claude: claude
        }
    }

    private static let modelCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._:/+[]@-")

    package static func validModel(_ id: String) -> Bool {
        !id.isEmpty && id.utf8.count <= 180 && id.first != "-" && id.unicodeScalars.allSatisfy(modelCharacters.contains)
    }
}

package struct IntentModelStore: Sendable {
    private let file: URL

    package init(home: URL) {
        file = home.appending(path: "models/intent/selection.json")
    }

    package func load() throws -> IntentModelSettings {
        let data: Data
        do { data = try Data(contentsOf: file) } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .init()
        }
        let selection = try JSONDecoder().decode(IntentModelSettings.self, from: data)
        try validate(selection)
        return selection
    }

    package func save(_ selection: IntentModelSettings) throws {
        try validate(selection)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(selection).write(to: file, options: .atomic)
    }

    private func validate(_ selection: IntentModelSettings) throws {
        guard IntentModelSettings.validModel(selection.codex.model),
            IntentModelSettings.validModel(selection.claude.model),
            IntentModelSettings.Source.codex.efforts.contains(selection.codex.effort),
            IntentModelSettings.Source.claude.efforts.contains(selection.claude.effort)
        else { throw CoreFailure("Invalid intent model or reasoning effort.") }
    }
}
