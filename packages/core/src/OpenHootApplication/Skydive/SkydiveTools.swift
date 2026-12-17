import Foundation
import OpenHootContracts

/// Validate native agent-desktop calls against the catalog for this session.
struct SkydiveTools: Sendable {
    let catalog: SkydiveMCPCatalog?
    let plannerDefinitions: Data
    private let previewCoordinates: Bool
    enum Invalid: Error { case tool, arguments }

    init(catalog data: Data? = nil, screenshots: Bool = true, previewCoordinates: Bool = false) throws {
        self.previewCoordinates = screenshots && previewCoordinates
        catalog = try data.map {
            try SkydiveMCPCatalog($0, screenshots: screenshots, previewCoordinates: previewCoordinates)
        }
        plannerDefinitions = catalog?.nativeDefinitions ?? Data("[]".utf8)
    }

    /// Give the planner the actual argument contract without echoing rejected values back into context.
    func rejection(_ name: String, data: Data) -> String {
        let message = "Not executed. Invalid arguments for " + name + "."
        let schemas = plannerDefinitions
        guard let entries = try? JSONSerialization.jsonObject(with: schemas) as? [[String: Any]],
            let function = entries.compactMap({ $0["function"] as? [String: Any] })
                .first(where: { $0["name"] as? String == name }),
            let schema = function["parameters"] as? [String: Any],
            let fields = schema["properties"] as? [String: [String: Any]]
        else { return message }
        let required = Set(schema["required"] as? [String] ?? [])
        let signature = fields.keys.sorted().prefix(24).map { key in
            key + (required.contains(key) ? "" : "?") + ":" + (fields[key]?["type"] as? String ?? "value")
        }.joined(separator: ", ")
        return message + " Received \(data.count) bytes. Available fields (? optional): "
            + String(signature.prefix(640))
    }

    func parse(_ name: String, data: Data) throws -> SkydiveAction {
        if let catalog, name.hasPrefix("desktop_") {
            var arguments = data
            var frameID: String?
            if previewCoordinates, SkydiveActionPreview.pixelTools.contains(name), data.count <= 16_384,
                var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                let value = fields.removeValue(forKey: "frame_id")
            {
                guard let id = value as? String, SkydiveActionPreview.validID(id) else { throw Invalid.arguments }
                frameID = id
                arguments = try JSONSerialization.data(
                    withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
            }
            guard let wire = catalog.wireArguments(name, arguments: arguments) else { throw Invalid.arguments }
            var action = SkydiveAction(target: name, arguments: wire)
            action.frameID = frameID
            return action
        }
        throw Invalid.tool
    }
}
