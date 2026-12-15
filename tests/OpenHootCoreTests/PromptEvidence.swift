import Foundation

/// Optional export of synthetic fixtures through real request adapters, never production data.
func recordPromptEvidence(_ name: String, payload: [String: Any]) throws {
    guard let path = ProcessInfo.processInfo.environment["OPENHOOT_PROMPT_EVIDENCE_DIR"] else {
        return
    }
    let directory = URL(fileURLWithPath: path, isDirectory: true)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let data = try JSONSerialization.data(
        withJSONObject: [
            "provenance": "Synthetic offline fixture captured from the real request adapter",
            "payload": payload,
        ],
        options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    try data.write(to: directory.appendingPathComponent(name + ".json"), options: .atomic)
}
