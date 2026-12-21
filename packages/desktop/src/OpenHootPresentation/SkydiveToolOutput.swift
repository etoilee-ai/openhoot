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
        case .interruptedBatch(let completed, let total):
            preview = nil
            summary = L10n.text(
                "已完整下发 \(completed)/\(total) 步。下一步拖动中断，效果待核实。后续步骤未执行。",
                "\(completed)/\(total) steps dispatched. Next drag interrupted. Later steps did not run.")
        case .partialGesture(let completed, let started, let total):
            preview = nil
            summary = L10n.text(
                "共 \(total) 段，已开始 \(started) 段，已完成 \(completed) 段。",
                "\(started) of \(total) paths started, \(completed) completed.")
        case .delivered("Pointer input posted. Effect unverified."):
            preview = nil
            summary = L10n.text("已下发指针操作，效果待核实。", "Pointer input dispatched. Effect unverified.")
        case .delivered("Drag posted. Effect unverified."):
            preview = nil
            summary = L10n.text("已下发拖动操作，效果待核实。", "Drag dispatched. Effect unverified.")
        case .delivered(let text)
        where tool == "desktop_press" && text.hasPrefix("Key dispatched to foreground window w-"):
            preview = nil
            summary = L10n.text("按键已下发到前台窗口，效果待核实。", "Key dispatched to the foreground window. Effect unverified.")
        case .delivered(let text)
        where tool == "desktop_type" && text.hasPrefix("Text dispatched to focused editor in window w-"):
            preview = nil
            summary = L10n.text("文本已下发到当前输入框，效果待核实。", "Text dispatched to the focused editor. Effect unverified.")
        case .delivered(let text)
        where tool == "desktop_type" && text.hasPrefix("Literal keyboard input dispatched to w-"):
            preview = nil
            summary = L10n.text("文本已下发到前台窗口，效果待核实。", "Text dispatched to the foreground window. Effect unverified.")
        case .verified(let text), .inputObserved(let text), .delivered(let text), .uncertain(let text),
            .blocked(let text), .focusOnly(let text), .retryableObservation(let text):
            let code = String(text.prefix(48).prefix { !$0.isWhitespace })
            if case .retryableObservation = outcome, let message = SkydiveToolDiagnostic.pointerPreflight(text) {
                preview = nil
                summary = message
            } else if SkydiveToolDiagnostic.reason(code) != nil {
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
        let body =
            text.hasPrefix("Window changes sampled during input ")
            ? text.split(separator: "\n", maxSplits: 1).last ?? "" : text[...]
        guard body.first == "{" || body.first == "[",
            let json = try? JSONSerialization.jsonObject(with: Data(body.utf8))
        else { return size }
        if let list = json as? [Any] {
            if tool == "desktop_list_windows", let windows = list as? [[String: Any]] {
                let visible = windows.filter { $0["visible"] as? Bool == true && $0["minimized"] as? Bool != true }
                let accessible = visible.filter { $0["accessible"] as? Bool == true }.count
                return L10n.text(
                    "返回 \(windows.count) 个窗口，\(visible.count) 个可见，其中 \(accessible) 个可通过辅助功能读取。",
                    "\(windows.count) windows returned · \(visible.count) visible · \(accessible) visible and accessible"
                )
            }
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
            if let retry = disposition["retry"] as? String, retry == "safe" || retry == "unsafe" {
                return status + " · "
                    + (retry == "safe"
                        ? L10n.text("可安全重试", "Safe to retry")
                        : L10n.text("重复操作可能产生副作用", "Repeating may have side effects"))
            }
            return status
        }
        return size
    }
}
