import Foundation

/// A single timed gesture. No key state may carry over to a later tool call.
package struct SkydiveKeyHold: Sendable, Equatable {
    package static let name = "desktop_hold"
    package static let directions = ["up", "down", "left", "right"]
    package static let durationRange = 40...2500

    package let keys: [String]
    package let durationMS: Int

    package init?(keys: [String], durationMS: Int) {
        guard Self.durationRange.contains(durationMS), (1...2).contains(keys.count),
            keys.allSatisfy(Self.directions.contains)
        else { return nil }
        if keys.count == 2 {
            let vertical = ["up", "down"]
            guard vertical.contains(keys[0]) != vertical.contains(keys[1]) else { return nil }
        }
        self.keys = keys
        self.durationMS = durationMS
    }

    package init?(data: Data) {
        guard data.count <= 16_384,
            let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any], fields.count == 2,
            let keys = fields["keys"] as? [String], let number = fields["duration_ms"] as? NSNumber,
            CFGetTypeID(number) != CFBooleanGetTypeID(), !CFNumberIsFloatType(number),
            let duration = Int(exactly: number)
        else { return nil }
        self.init(keys: keys, durationMS: duration)
    }

    package static var definition: [String: Any] {
        typealias Object = [String: Any]
        let properties: Object = [
            "keys": [
                "type": "array", "items": ["type": "string", "enum": directions] as Object,
                "uniqueItems": true, "minItems": 1, "maxItems": 2,
                "description": "One arrow or a pair with one horizontal and one vertical arrow.",
            ] as Object,
            "duration_ms": [
                "type": "integer", "minimum": durationRange.lowerBound, "maximum": durationRange.upperBound,
            ] as Object,
        ]
        let function: Object = [
            "name": name,
            "description":
                "Hold arrows together, then release. Requires a recent shared preview of the focused surface.",
            "parameters": [
                "type": "object", "properties": properties, "required": ["keys", "duration_ms"],
                "additionalProperties": false,
            ] as Object,
        ]
        return ["type": "function", "function": function]
    }
}
