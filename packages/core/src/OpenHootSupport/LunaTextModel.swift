/// Dictation and short text edits use the same visible, versioned priority text models.
package enum LunaTextModel {
    package static func candidate(_ row: [String: Any]) -> (id: String, version: [UInt])? {
        guard row["hidden"] as? Bool != true, let id = row["model"] as? String,
            id.hasPrefix("gpt-"), id.hasSuffix("-luna"),
            (row["inputModalities"] as? [String])?.contains("text") == true,
            (row["serviceTiers"] as? [[String: Any]])?.contains(where: { $0["id"] as? String == "priority" }) == true
        else { return nil }
        let numbers = id.dropFirst("gpt-".count).dropLast("-luna".count)
        let parts = numbers.split(separator: ".", omittingEmptySubsequences: false)
        var version = [UInt]()
        for part in parts {
            guard part.allSatisfy({ $0.isASCII && $0.isNumber }), let value = UInt(part) else { return nil }
            version.append(value)
        }
        guard let major = version.first, major > 0 else { return nil }
        return (id, version)
    }
}
