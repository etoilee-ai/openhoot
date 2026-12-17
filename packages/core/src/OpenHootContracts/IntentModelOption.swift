import Foundation

/// One selectable model, or "default" to follow the local CLI's choice.
package struct IntentModelOption: Codable, Equatable, Identifiable, Sendable {
    package let id: String
    package let name: String
    /// Nil when this CLI does not report a capability. An empty list means no explicit effort.
    package let efforts: [String]?
    package let defaultEffort: String?
    package let supportsFast: Bool?
    package let supportsImages: Bool?
    /// Concrete model from the CLI's effective settings for the "default" option.
    package var resolvedModel: String?

    package init(
        id: String, name: String, efforts: [String]? = nil, defaultEffort: String? = nil,
        supportsFast: Bool? = nil, supportsImages: Bool? = nil, resolvedModel: String? = nil
    ) {
        self.id = id
        self.name = name
        self.efforts = efforts
        self.defaultEffort = defaultEffort
        self.supportsFast = supportsFast
        self.supportsImages = supportsImages
        self.resolvedModel = resolvedModel
    }
}

/// A catalog refresh exposes usable choices before optional CLI metadata finishes.
package struct IntentModelCatalogUpdate: Codable, Sendable {
    package let options: [IntentModelOption]
    package let complete: Bool

    package init(options: [IntentModelOption], complete: Bool) {
        self.options = options
        self.complete = complete
    }
}
