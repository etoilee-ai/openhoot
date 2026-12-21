import Foundation
import OpenHootContracts

/// Validate native agent-desktop calls against the catalog for this session.
struct SkydiveTools: Sendable {
    let catalog: SkydiveMCPCatalog?
    let plannerDefinitions: Data
    let planCatalog: SkydivePlan.Catalog?
    private let previewCoordinates: Bool
    enum Invalid: Error { case tool, arguments }

    let supportsControl: Bool
    init(catalog data: Data? = nil, screenshots: Bool = true, previewCoordinates: Bool = false, control: Bool = false)
        throws
    {
        self.previewCoordinates = screenshots && previewCoordinates
        catalog = try data.map {
            try SkydiveMCPCatalog(
                $0, scope: .interaction, screenshots: screenshots, previewCoordinates: previewCoordinates)
        }
        let base: Data
        if let catalog, let plan = SkydivePlan.Catalog(catalog),
            let definitions = try? plan.addingDefinition(to: catalog.nativeDefinitions)
        {
            planCatalog = plan
            base = definitions
        } else {
            planCatalog = nil
            base = catalog?.nativeDefinitions ?? Data("[]".utf8)
        }
        if control, self.previewCoordinates, let catalog,
            !catalog.contains(SkydiveVision.name), !catalog.contains(SkydiveControlSpace.name),
            var entries = try JSONSerialization.jsonObject(with: base) as? [[String: Any]]
        {
            if catalog.contains("desktop_screenshot") { entries.append(SkydiveVision.definition) }
            if catalog.supportsVisualControl {
                entries.append(SkydiveControlSpace.definition(pointer: catalog.supportsPointClick))
                entries.append(SkydiveKeyHold.definition)
            }
            plannerDefinitions = try JSONSerialization.data(withJSONObject: entries, options: [.sortedKeys])
            supportsControl = catalog.supportsVisualControl
        } else {
            plannerDefinitions = base
            supportsControl = false
        }
    }

    /// Give the planner the actual argument contract without echoing rejected values back into context.
    func rejection(_ name: String, data: Data) -> String {
        var message = "Not executed. Invalid arguments for " + name + "."
        if let catalog {
            guard let input = try? nativeInput(name, data: data) else {
                return message
                    + " frame_id is the latest 12-character lowercase hex string, top level only. Use image xy or drag pixel endpoints/paths, never window-relative points or refs."
            }
            if name == "desktop_batch" {
                if let issue = catalog.batchRejection(input.arguments) {
                    return message + " " + String(issue.prefix(640))
                }
            } else if let issue = catalog.actionRejection(name, arguments: input.arguments) {
                message += " " + String(issue.prefix(320))
            }
        }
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

    func parse(_ name: String, data: Data, references: Set<String> = []) throws -> SkydiveAction {
        guard let catalog, name.hasPrefix("desktop_") else { throw Invalid.tool }
        if name == SkydiveKeyHold.name && !supportsControl { throw Invalid.arguments }
        let input = try nativeInput(name, data: data)
        guard let wire = catalog.wireArguments(name, arguments: input.arguments, references: references)
        else { throw Invalid.arguments }
        var action = SkydiveAction(target: name, arguments: wire)
        action.frameID = input.frameID
        return action
    }

    private func nativeInput(_ name: String, data: Data) throws -> (arguments: Data, frameID: String?) {
        guard previewCoordinates, SkydiveActionPreview.pixelTools.contains(name), data.count <= 16_384,
            var fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let value = fields.removeValue(forKey: "frame_id")
        else { return (data, nil) }
        guard let id = value as? String, SkydiveActionPreview.validID(id),
            fields["window_xy"] == nil, fields["window_id"] == nil, fields["from"] == nil, fields["to"] == nil
        else { throw Invalid.arguments }
        let arguments = try JSONSerialization.data(
            withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
        return (arguments, id)
    }
}
