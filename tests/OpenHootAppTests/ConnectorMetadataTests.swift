import CoreFoundation
import Foundation
import OpenHootConnectorContracts
import OpenHootConnectors
import XCTest

@MainActor final class ConnectorMetadataTests: XCTestCase {
    /// OpenHoot Computer Use is the only set of tools OpenHoot serves; its manifest is checked like the
    /// wire format it is.
    func testComputerUseHasOneValidRegisteredManifest() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let file = root.appendingPathComponent("packages/connectors/src/OpenHootComputerUse/manifest.json")
        let data = try Data(contentsOf: file)
        let definition = try JSONDecoder().decode(ConnectorDefinition.self, from: data)

        // Codable ignores unknown keys. A round trip catches misspellings in the bundled file.
        let encoded = try JSONEncoder().encode(definition)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: data) as? NSDictionary,
            try JSONSerialization.jsonObject(with: encoded) as? NSDictionary, "Unsupported or misplaced metadata field")
        XCTAssertEqual(ConnectorRegistry.definitions, [definition])
        XCTAssertEqual(definition.schemaVersion, 1)
        XCTAssertEqual(definition.id, .official("computer-use"))
        XCTAssertEqual(definition.platform, .macOS)
        XCTAssertEqual(definition.serverName, "openhoot_computer_use")
        for text in [definition.name, definition.summary, definition.instructions] { assertText(text) }

        let tools = definition.tools.declarations
        XCTAssertFalse(tools.isEmpty)
        assertUniqueNames(tools.map(\.name))
        for tool in tools { try validate(tool) }
    }

    func testOnlyBindingsWithoutAnIDFallBackToTheServerName() throws {
        let definition = try XCTUnwrap(ConnectorRegistry.definitions.first)
        func matches(_ name: String, id: ConnectorID?) -> Bool {
            definition.matches(
                MCPServerBinding(
                    name: name, displayName: name, connectorID: id, connectionID: UUID(),
                    transport: .stdio(command: "fixture", arguments: [], environment: [:])))
        }
        XCTAssertTrue(matches("renamed", id: definition.id))
        XCTAssertFalse(matches(definition.serverName, id: .custom(UUID())))
        XCTAssertTrue(matches(definition.serverName, id: nil))
        XCTAssertFalse(matches("other", id: nil))
    }

    private func validate(_ tool: LocalConnectorTool) throws {
        try XCTContext.runActivity(named: tool.name) { _ in
            assertText(tool.display.title)
            assertText(tool.display.detail)
            assertText(tool.description)
            let wire = tool.schema
            let input = try XCTUnwrap(wire["inputSchema"] as? NSDictionary)
            XCTAssertEqual(
                input, try JSONSerialization.jsonObject(with: JSONEncoder().encode(tool.inputSchema)) as? NSDictionary)
            XCTAssertEqual(input["type"] as? String, "object")
            XCTAssertEqual(input["additionalProperties"] as? Bool, false)
            let properties = try XCTUnwrap(input["properties"] as? [String: [String: Any]])
            let required = try XCTUnwrap(input["required"] as? [String])
            assertUniqueNames(Array(properties.keys))
            XCTAssertEqual(Set(required).count, required.count)
            XCTAssertTrue(Set(required).isSubset(of: properties.keys), "Required arguments must be declared")
            for (name, field) in properties {
                assertText(try XCTUnwrap(field["description"] as? String, name))
                let type = try XCTUnwrap(field["type"] as? String)
                if let choices = field["enum"] as? [String] {
                    XCTAssertEqual(type, "string", name)
                    XCTAssertFalse(choices.isEmpty, name)
                    XCTAssertEqual(Set(choices).count, choices.count, name)
                }
                if field["minLength"] != nil || field["maxLength"] != nil || field["format"] != nil {
                    XCTAssertEqual(type, "string", name)
                    let min = field["minLength"] as? Int ?? 0
                    XCTAssertGreaterThanOrEqual(min, 0, name)
                    XCTAssertLessThanOrEqual(min, field["maxLength"] as? Int ?? .max, name)
                }
                if field["minimum"] != nil || field["maximum"] != nil {
                    XCTAssertTrue(["integer", "number"].contains(type), name)
                    let lower = field["minimum"] as? Double ?? -.infinity
                    let upper = field["maximum"] as? Double ?? .infinity
                    XCTAssertLessThanOrEqual(lower, upper, name)
                }
                if let value = field["default"] { try validateDefault(value, type: type, field: field, name: name) }
            }
        }
    }

    private func validateDefault(_ value: Any, type: String, field: [String: Any], name: String) throws {
        if type == "string" {
            let string = try XCTUnwrap(value as? String, name)
            let length = string.unicodeScalars.count
            XCTAssertGreaterThanOrEqual(length, field["minLength"] as? Int ?? 0, name)
            XCTAssertLessThanOrEqual(length, field["maxLength"] as? Int ?? .max, name)
            if let choices = field["enum"] as? [String] { XCTAssertTrue(choices.contains(string), name) }
        } else {
            let number = try XCTUnwrap(value as? NSNumber, name)
            XCTAssertEqual(CFGetTypeID(number) == CFBooleanGetTypeID(), type == "boolean", name)
            if type == "integer" { XCTAssertNotNil(value as? Int, name) }
            XCTAssertGreaterThanOrEqual(number.doubleValue, field["minimum"] as? Double ?? -.infinity, name)
            XCTAssertLessThanOrEqual(number.doubleValue, field["maximum"] as? Double ?? .infinity, name)
        }
    }

    private func assertText(_ text: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, file: file, line: line)
    }

    private func assertUniqueNames(_ names: [String]) {
        XCTAssertEqual(Set(names).count, names.count, "Duplicate tools, aliases or arguments")
        for name in names { XCTAssertNotNil(name.wholeMatch(of: /[A-Za-z0-9_.-]{1,128}/), name) }
    }
}
