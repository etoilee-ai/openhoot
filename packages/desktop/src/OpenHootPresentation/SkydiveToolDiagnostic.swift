import Foundation
import OpenHootContracts
import OpenHootInterface

/// Tool output can contain typed values, paths, window titles and screen contents.
/// Diagnostics retain only app-owned messages and bounded indices from batch receipts.
enum SkydiveToolDiagnostic {
    struct Batch {
        let observedOnly: Bool
        let issue: String?

        init?(_ text: String) {
            guard text.utf8.count <= 8192,
                let report = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any],
                let rows = report["results"] as? [[Any]], (1...64).contains(rows.count)
            else { return nil }
            observedOnly =
                report["status"] as? String == "no_write"
                && rows.allSatisfy { $0.count == 3 && $0[2] as? String == "observed" }
            for (index, row) in rows.enumerated() where row.count >= 3 {
                let error = row.count == 4 ? (row[3] as? String).flatMap(SkydiveToolDiagnostic.reason) : nil
                let fallback: String?
                switch row[2] as? String {
                case "not_delivered", "not_started": fallback = L10n.text("未执行。", "The action did not run.")
                case "read_failed": fallback = L10n.text("未能读取界面。", "The read failed.")
                case "unknown": fallback = L10n.text("无法确认操作是否送达。", "Delivery could not be confirmed.")
                default: fallback = row.count == 4 ? L10n.text("工具报告了错误。", "The tool reported an error.") : nil
                }
                if let message = error ?? fallback {
                    issue = L10n.text("批次第 \(index + 1) 步。", "Batch step \(index + 1). ") + message
                    return
                }
            }
            switch report["stopped"] as? String {
            case "deadline": issue = L10n.text("批次超时，后续步骤未执行。", "The batch timed out before the remaining steps ran.")
            case "output_limit": issue = L10n.text("批次返回内容超过上限。", "The batch exceeded the output limit.")
            default: issue = nil
            }
        }
    }

    static func pointerPreflight(_ text: String) -> String? {
        if SkydiveOutcome.retryableObservation(text) == .displacedPointer
            || text == "Visual target changed. No input sent."
            || text.hasPrefix("The visual target changed since the preview.")
        {
            return L10n.text(
                "画面变化后无法确认目标仍在原位，未发送鼠标操作。",
                "The view changed and the target position couldn’t be confirmed. No mouse input was sent.")
        }
        if text.hasPrefix("No input sent. Unbound coordinates.") {
            return L10n.text(
                "坐标未关联当前画面或控件，未发送鼠标操作。",
                "The coordinates weren’t linked to a current frame or control. No mouse input was sent.")
        }
        if text.hasPrefix("The same spot was clicked and a later frame still looks identical.") {
            return L10n.text(
                "上次点击后画面未见变化，已跳过同一位置的重复点击。",
                "The view looked unchanged after the previous click. Skipped a second click at the same spot.")
        }
        return nil
    }

    static func explain(_ text: String, tool: String) -> String {
        if tool == "desktop_batch", let issue = Batch(text)?.issue { return issue }
        if let message = reason(String(text.prefix(48).prefix { $0 != " " })) { return message }
        if let message = pointerPreflight(text) { return message }

        // Some pre-dispatch checks run before MCP. Recognize their fixed prefixes,
        // never the coordinates, identifiers or other data following them.
        switch text {
        case _ where text.hasPrefix("Invalid image coordinates or mixed spaces."),
            _ where text.hasPrefix("Mapped coordinates exceeded"):
            return L10n.text(
                "图像坐标越界，或混用了不同的坐标系。", "Image coordinates were out of range or mixed with screen coordinates.")
        case _ where text.hasPrefix("Point outside the observed window"):
            return L10n.text("目标点在窗口外，或窗口位置已改变。", "The point was outside the observed window or the window moved.")
        case _ where text.hasPrefix("Frame or foreground expired."), _ where text.hasPrefix("Image no longer current."),
            _ where text.hasPrefix("Coordinates expired"), _ where text.hasPrefix("坐标已失效"):
            return L10n.text("画面已变化，之前的坐标已失效。", "The previous frame or coordinates expired.")
        case _ where text.hasPrefix("Foreground changed"), _ where text.hasPrefix("The window changed."),
            _ where text.hasPrefix("Focus changed."), _ where text.hasPrefix("窗口已切换"), _ where text.hasPrefix("输入位置已变"):
            return L10n.text("执行前，前台窗口或输入焦点发生了变化。", "The foreground window or input focus changed before dispatch.")
        case _ where text.hasPrefix("Invalid pointer"), _ where text.hasPrefix("The tool or target is unavailable."),
            _ where text.hasPrefix("工具参数或目标已失效"):
            return L10n.text("工具参数无效，或目标不可用。", "The tool arguments were invalid or the target was unavailable.")
        case _ where text.hasPrefix("No unobscured foreground window"), "Foreground window unavailable.":
            return L10n.text("无法确认未被遮挡的前台窗口。", "No unobscured foreground window could be confirmed.")
        case _ where text.hasPrefix("No gesture started."), _ where text.hasPrefix("Pointer paths require foreground"):
            return L10n.text("手势未开始，无法确认前台输入条件。", "The gesture could not start in the foreground.")
        case _ where text.hasPrefix("No key held. The preview expired."):
            return L10n.text("画面已过期，未按下方向键。", "The preview expired before the key press.")
        case _ where text.hasPrefix("No key held. Another keyboard"):
            return L10n.text("检测到其他键盘输入，未按下方向键。", "Skipped the hold during other keyboard input.")
        case _ where text.hasPrefix("No key held. Inspect"):
            return L10n.text("焦点已变化或位于输入框内，未按下方向键。", "Focus changed or is in an editable field.")
        case _ where text.hasPrefix("No key held."):
            return L10n.text("未按下方向键，请检查前台窗口、焦点和输入权限。", "No key was held. Check window focus and input access.")
        case _ where text.hasPrefix("This control cannot accept text."), _ where text.hasPrefix("该控件不可输入文字"):
            return L10n.text("目标控件不支持输入文字。", "The control cannot accept text.")
        case _ where text.hasPrefix("macOS denied"), _ where text.hasPrefix("macOS 拒绝"),
            _ where text.hasPrefix("Allow Accessibility"),
            _ where text.hasPrefix("请先允许 OpenHoot 使用辅助功能"):
            return permission
        case _ where text.hasPrefix("agent-desktop blocked"), _ where text.hasPrefix("agent-desktop 策略拒绝"):
            return policy
        case "Screenshots are off.", "截图已关闭": return L10n.text("已在设置中关闭截屏。", "Screenshots are off in settings.")
        default: return L10n.text("工具没有提供可显示的原因。", "The tool provided no shareable reason.")
        }
    }

    private static var permission: String { L10n.text("macOS 未允许这次操作。", "macOS denied permission for this action.") }
    private static var policy: String {
        L10n.text("agent-desktop 策略拒绝了这次操作。", "An agent-desktop policy blocked the action.")
    }

    static func reason(_ code: String) -> String? {
        switch code {
        case "PREVIEW_NO_REGION":
            L10n.text(
                "无法确定可共享的文档区域，可改用控件信息。",
                "No shareable document area could be verified. Controls may still be available.")
        case "PREVIEW_NATIVE_OFF":
            L10n.text("未开启原生窗口共享，仍可读取控件。", "Native window sharing is off. Controls may still be available.")
        case "PREVIEW_COVERED":
            L10n.text("原生窗口被遮挡，无法提供预览。", "An overlay prevented a native window preview.")
        case "PREVIEW_NOT_READY":
            L10n.text("暂时无法核实原生窗口的最新画面。", "A current native window frame could not be verified.")
        case "PREVIEW_BOUNDS":
            L10n.text(
                "无法核实窗口的位置或大小，之前的坐标已失效。",
                "The window position or size could not be verified. Previous coordinates are stale.")
        case "PREVIEW_FOREGROUND":
            L10n.text(
                "截屏时前台窗口或焦点发生变化，未共享图像。", "The foreground window or focus changed during capture. No image was shared.")
        case "PREVIEW_CHANGED":
            L10n.text("文档或可见区域发生变化，未共享图像。", "The document or its visible area changed. No image was shared.")
        case "WEB_STALE": L10n.text("网页或控件已改变。", "The page or control changed.")
        case "WEB_TARGET": L10n.text("该网页控件不支持这项操作。", "Unsupported action for this page control.")
        case "WEB_OCCLUDED": L10n.text("目标已移动或被遮挡。", "The page control moved or was covered.")
        case "WEB_TIMEOUT": L10n.text("浏览器未及时确认目标位置。", "The browser hit test timed out.")
        case "WEB_VALUE": L10n.text("未能核实输入框内容。", "The field could not be verified.")
        case "TARGET_OCCLUDED": L10n.text("其他内容遮挡了目标。", "Another element was covering the target.")
        case "TARGET_HIT_UNKNOWN": L10n.text("无法确认点击会落在哪个控件上。", "The control under the pointer could not be confirmed.")
        case "TARGET_HIDDEN": L10n.text("目标当前不可见。", "The target was not visible.")
        case "TARGET_UNSTABLE": L10n.text("目标位置尚未稳定。", "The target was still moving.")
        case "TARGET_DISABLED": L10n.text("目标控件已停用。", "The target was disabled.")
        case "TARGET_NOT_EDITABLE": L10n.text("目标控件不可编辑。", "The target was not editable.")
        case "TARGET_ACTION_UNSUPPORTED", "ACTION_NOT_SUPPORTED":
            L10n.text("目标不支持这项操作。", "The target does not support this action.")
        case "STALE_REF", "SNAPSHOT_NOT_FOUND": L10n.text("控件引用已过期。", "The control reference expired.")
        case "INVALID_ARGS": L10n.text("工具不支持这组参数。", "The tool rejected the arguments.")
        case "PERM_DENIED": permission
        case "POLICY_DENIED": policy
        case "SHORTCUT_BLOCKED": L10n.text("受保护的快捷键未发送。", "A protected keyboard shortcut was not sent.")
        case "PROCESS_FOCUS":
            L10n.text("未能确认应用的键盘焦点，未发送按键。", "Couldn’t verify keyboard focus in the app. No keys were sent.")
        case "EDITOR_CLICK_REQUIRED":
            L10n.text("未确认选中了目标输入框，未输入文字。", "Couldn’t verify the intended editor. No text was entered.")
        case "KEY_DRAFT_UNBOUND":
            L10n.text(
                "找到了相同文字，但无法确认它在原输入框中，未发送按键。",
                "Matching text was visible but could not be linked to the original editor. No key was sent.")
        case "KEY_DISPATCH_BLOCKED":
            L10n.text("前台窗口或键盘访问状态已变化，未发送按键。", "The front window or keyboard access changed. No key was sent.")
        case "KEY_TARGET_CHANGED":
            L10n.text("原输入框或焦点已变化，未发送按键。", "The original editor or focus changed. No key was sent.")
        case "KEY_DRAFT_UNREADABLE":
            L10n.text("未能读取原输入框的当前画面，未发送按键。", "Couldn’t read the original editor. No key was sent.")
        case "KEY_DRAFT_MISMATCH":
            L10n.text(
                "未能核实原输入框中的完整内容，未发送按键。", "Couldn’t verify the exact text in the original editor. No key was sent.")
        case "APP_NOT_FOUND": L10n.text("找不到目标应用。", "The app was not found.")
        case "ELEMENT_NOT_FOUND": L10n.text("找不到匹配的控件。", "No matching control was found.")
        case "WINDOW_NOT_FOUND": L10n.text("找不到匹配的窗口。", "No matching window was found.")
        case "AMBIGUOUS_TARGET": L10n.text("多个目标同时匹配。", "More than one target matched.")
        case "ACTION_FAILED": L10n.text("agent-desktop 未能完成操作。", "agent-desktop could not complete the action.")
        case "APP_UNRESPONSIVE": L10n.text("目标应用未响应。", "The app did not respond.")
        case "TIMEOUT": L10n.text("工具请求超时。", "The tool request timed out.")
        case "TREE_TOO_LARGE", "unreadable": L10n.text("无法完整读取控件树。", "The control tree could not be read in full.")
        default: nil
        }
    }
}
