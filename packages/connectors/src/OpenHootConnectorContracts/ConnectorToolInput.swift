import Foundation

/// The JSON Schema subset OpenHoot publishes and validates for its own MCP tools.
package struct ConnectorToolInput: Codable, Equatable, Sendable {
    enum ObjectType: String, Codable { case object }
    enum FieldType: String, Codable { case string, integer, number, boolean }
    struct Field: Codable, Equatable, Sendable {
        let type: FieldType
        let description: String
        let `enum`: [String]?
        let minLength: Int?
        let maxLength: Int?
        let minimum: Double?
        let maximum: Double?
        let format: String?
        let `default`: DefaultValue?

        var schema: [String: Any] {
            var result: [String: Any] = ["type": type.rawValue, "description": description]
            result["enum"] = self.enum
            result["minLength"] = minLength
            result["maxLength"] = maxLength
            result["minimum"] = minimum
            result["maximum"] = maximum
            result["format"] = format
            result["default"] = self.default?.value
            return result
        }

        func contains(_ number: Double) -> Bool {
            number >= (minimum ?? -.infinity) && number <= (maximum ?? .infinity)
        }
    }

    enum DefaultValue: Codable, Equatable, Sendable {
        case string(String)
        case integer(Int)
        case number(Double)
        case boolean(Bool)

        var value: Any {
            switch self {
            case .string(let value): value
            case .integer(let value): value
            case .number(let value): value
            case .boolean(let value): value
            }
        }

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if let string = try? value.decode(String.self) {
                self = .string(string)
            } else if let bool = try? value.decode(Bool.self) {
                self = .boolean(bool)
            } else if let int = try? value.decode(Int.self) {
                self = .integer(int)
            } else {
                self = .number(try value.decode(Double.self))
            }
        }

        func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .string(let string): try value.encode(string)
            case .integer(let integer): try value.encode(integer)
            case .number(let number): try value.encode(number)
            case .boolean(let bool): try value.encode(bool)
            }
        }
    }

    let type: ObjectType
    let properties: [String: Field]
    let required: [String]
    let additionalProperties: Bool

    var schema: [String: Any] {
        [
            "type": type.rawValue, "properties": properties.mapValues(\.schema), "required": required,
            "additionalProperties": additionalProperties,
        ]
    }
}
