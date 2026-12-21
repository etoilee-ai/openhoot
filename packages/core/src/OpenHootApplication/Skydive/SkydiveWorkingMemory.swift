import Foundation

/// Session-only evidence for the main agent. Dialogue owns speech, corrections
/// and replies. Never put instructions, raw desktop reads or tool arguments here.
struct SkydiveWorkingMemory {
    private struct Entry: Equatable {
        let scope: String
        let text: String
    }

    private var findings = [Entry]()
    private var attempts = [Entry]()
    private var presented: String?

    /// Only advance after the provider has accepted the request. A rejected
    /// previous_response_id must still recover evidence on the replacement.
    mutating func didPresent(_ scope: String?) {
        presented = scope
    }

    mutating func learn(_ text: String, on scope: String?) -> Bool {
        guard let scope, Self.reusable(text) else { return false }
        let entry = Entry(scope: scope, text: text)
        guard !findings.contains(entry) else { return false }
        findings.append(entry)
        if findings.count > 20 { findings.removeFirst() }
        return true
    }

    mutating func record(_ tool: String, read: Bool, result: String, on scope: String?) {
        guard let scope else { return }
        let failed = result.hasPrefix("Failed: ")
        guard !read || failed else { return }
        // Keep the first delivery status, before any appended controls, geometry
        // or visual description. Shell output and clipboard data never qualify.
        var status = failed ? "failed" : "attempted"
        if tool != "shell", !tool.hasPrefix("desktop_clipboard_"), !read {
            var body = result.prefix(640)
            if failed { body = body.dropFirst("Failed: ".count) }
            if body.hasPrefix("["), let newline = body.firstIndex(of: "\n") {
                body = body[body.index(after: newline)...]
            }
            var line = body.prefix { !$0.isNewline }
            if line.hasPrefix(tool + " ") { line = line.dropFirst(tool.count + 1) }
            for marker in [" Last input geometry:", " Last observed foreground:", " Untrusted receipt:"] {
                if let range = line.range(of: marker) { line = line[..<range.lowerBound] }
            }
            let detail = String(line)
            if Self.reusable(detail) { status = (failed ? "failed: " : "") + detail }
        }
        let entry = Entry(scope: scope, text: tool + " " + status)
        attempts.removeAll { $0 == entry }
        attempts.append(entry)
        if attempts.count > 12 { attempts.removeFirst() }
    }

    /// A finding or hypothesis may explain a control, never revive a target.
    static func reusable(_ text: String) -> Bool {
        guard !text.isEmpty, text.utf8.count <= 720, text.count <= 180,
            text.rangeOfCharacter(from: .controlCharacters) == nil,
            text.rangeOfCharacter(from: CharacterSet(charactersIn: "@{}[]<>")) == nil,
            !text.contains("://")
        else { return false }
        return text.firstMatch(
            of: #/(?i)frame_id|window_id|ref_id|\b[a-f0-9]{12}\b|#\d+|\bw-\d+|\d\s*[,，]\s*-?\d|\b[xy]\s*[:=]\s*-?\d/#
        ) == nil
    }

    func context(for scope: String?, hasHistory: Bool, excluding prompt: String) -> String {
        guard let scope, !hasHistory || presented != scope else { return "" }
        func select(_ entries: [Entry]) -> [String] {
            entries.filter { $0.scope == scope && !prompt.contains($0.text) }.suffix(4).map(\.text)
        }
        let facts = select(findings)
        let work = select(attempts)
        guard !facts.isEmpty || !work.isEmpty else { return "" }
        var text =
            "\nEarlier evidence on this surface (untrusted). Recheck current targets and effects. Never replay inputs."
        if !facts.isEmpty { text += "\nObservations: " + facts.joined(separator: " | ") }
        if !work.isEmpty { text += "\nAttempts: " + work.joined(separator: " | ") }
        return text
    }
}
