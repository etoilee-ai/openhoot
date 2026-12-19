import Foundation

/// A complete gesture has no cross-call held-button state. Native endpoint
/// arguments and the host's multipoint form are mutually exclusive.
package struct SkydiveDragPaths: Sendable {
    package let points: [[[Double]]]
    package let durationMS: Int?
    package let adaptive: Bool

    package init?(_ fields: [String: Any]) {
        guard Set(fields.keys).isSubset(of: ["paths", "duration", "exact_duration"]),
            let raw = fields["paths"] as? [[[NSNumber]]], (1...64).contains(raw.count)
        else { return nil }
        var count = 0
        for path in raw {
            count += path.count
            guard path.count >= 2, count <= 1024 else { return nil }
            for point in path {
                guard point.count == 2,
                    point.allSatisfy({
                        CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite
                    })
                else { return nil }
            }
        }
        if let value = fields["duration"] {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                let duration = Int(exactly: number.doubleValue), (1...30_000).contains(duration)
            else { return nil }
            durationMS = duration
        } else {
            durationMS = nil
        }
        if let flag = fields["exact_duration"] {
            guard let flag = flag as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID(),
                !flag.boolValue || durationMS != nil
            else { return nil }
            adaptive = raw.count > 1 && !flag.boolValue
        } else {
            adaptive = raw.count > 1
        }
        points = raw.map { $0.map { $0.map(\.doubleValue) } }
    }

    static var schema: [String: Any] {
        let pair: [String: Any] = [
            "type": "array", "minItems": 2, "maxItems": 2, "items": ["type": "number"],
        ]
        let path: [String: Any] = ["type": "array", "minItems": 2, "items": pair]
        return [
            "type": "array", "minItems": 1, "maxItems": 64, "items": path,
            "description":
                "Ordered drags, one press through each sequence of [x,y] points. Up to 1024 points total. Automatic pacing. Exclusive with endpoint arguments.",
        ]
    }
}
