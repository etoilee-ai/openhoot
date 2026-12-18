import Foundation
import OpenHootContracts
import OpenHootInterface

/// Screen text is useful while inspecting a call, but must not become a permanent
/// copy of a window. Generate archive metadata independently of the live preview.
struct SkydiveToolOutput {
    let preview: String?
    let summary: String?

    init(_ outcome: SkydiveOutcome, tool: String) {
        switch outcome {
        case .screenshot(let bytes):
            preview = nil
            summary = L10n.text(
                "截屏共 \(bytes.count) 字节。对话中不保留图片。",
                "Screenshot received (\(bytes.count) bytes). Images aren’t kept in chat.")
        case .partialInput(let confirmed, let requested):
            preview = nil
            let count = confirmed.map(String.init) ?? "?"
            summary = L10n.text(
                "已核实 \(count)/\(requested) 个 UTF-16 单元。", "Verified \(count)/\(requested) UTF-16 units.")
        case .partialGesture(let completed, let started, let total):
            preview = nil
            summary = L10n.text(
                "共 \(total) 段，已开始 \(started) 段，已完成 \(completed) 段。",
                "\(started) of \(total) paths started, \(completed) completed.")
        case .verified(let text), .inputObserved(let text), .delivered(let text), .uncertain(let text),
            .blocked(let text), .focusOnly(let text), .retryableObservation(let text):
            let code = String(text.prefix(48).prefix { !$0.isWhitespace })
            if SkydiveToolDiagnostic.reason(code) != nil {
                preview = nil
                summary = code
            } else if text.isEmpty {
                preview = nil
                summary = L10n.text("工具返回了空文本。", "The tool returned empty text.")
            } else {
                preview = SkydiveToolArguments.outputPreview(text)
                summary = Self.metadata(text, tool: tool)
            }
        }
    }

    private static let delivery: Set<String> = [
        "delivered_verified", "delivered_unverified", "not_delivered", "not_started", "unknown", "observed",
        "read_failed",
    ]

    private static func metadata(_ text: String, tool: String) -> String {
        let bytes = text.utf8.count
        let size = L10n.text("返回文本共 \(bytes) 字节。", "Returned \(bytes) bytes of text.")
        guard bytes <= 65_536 else { return size }
        if tool == "desktop_snapshot" || tool == "desktop_find" {
            let refs = text.split(separator: "\n").filter { $0.hasPrefix("@") }.count
            if refs > 0 { return L10n.text("返回了 \(refs) 个控件引用。", "Returned \(refs) control references.") }
        }
        guard text.first == "{" || text.first == "[",
            let json = try? JSONSerialization.jsonObject(with: Data(text.utf8))
        else { return size }
        if let list = json as? [Any] {
            return L10n.text("返回了 \(list.count) 项。", "Returned \(list.count) items.")
        }
        guard let fields = json as? [String: Any] else { return size }
        if tool == "desktop_batch", let rows = fields["results"] as? [[Any]], (1...64).contains(rows.count) {
            let lines = rows.enumerated().compactMap { index, row -> String? in
                guard row.count >= 3, let status = row[2] as? String, delivery.contains(status) else { return nil }
                var line = "\(index + 1). \(status)"
                if row.count == 4, let code = row[3] as? String, SkydiveToolDiagnostic.reason(code) != nil {
                    line += " · " + code
                }
                return line
            }
            if !lines.isEmpty { return lines.joined(separator: "\n") }
        }
        let result = fields["result"] as? [String: Any] ?? fields
        if let disposition = result["disposition"] as? [String: Any], let status = disposition["delivery"] as? String,
            delivery.contains(status)
        {
            return status
        }
        return size
    }
}
