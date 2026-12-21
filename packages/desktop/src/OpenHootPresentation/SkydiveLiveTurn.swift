import Foundation
import OpenHootContracts
import OpenHootInterface

/// One command can overlap native Codex activity and nested desktop calls.
@MainActor
package final class SkydiveLiveTurn {
    private let chat: SkydiveLiveChat
    private var phase: (id: UUID, name: String, start: ContinuousClock.Instant)?
    private var lastStep: UUID?
    private var pendingTyping: UUID?
    private var activities: [UUID: (row: UUID, start: ContinuousClock.Instant)] = [:]
    private var plan: (id: UUID, row: UUID, start: ContinuousClock.Instant, path: [String])?
    package private(set) var activeNativeTool: String?

    private var browser: (app: String, row: UUID, status: String)?

    private func browserStatus(_ code: String?) -> String? {
        guard let code else { return nil }
        switch code {
        case "connected": return L10n.text("插件已连接", "Extension connected")
        case "disconnected": return L10n.text("插件未连接", "Extension disconnected")
        case "waiting": return L10n.text("等候网页控件", "Waiting for page controls")
        case "restricted": return L10n.text("网页限制访问", "Page access restricted")
        case "inactive": return L10n.text("标签页未激活", "Tab inactive")
        case "mismatch": return L10n.text("网页与当前窗口不匹配", "Page and window do not match")
        case "invalid": return L10n.text("网页控件数据无效", "Invalid page controls")
        case "expired": return L10n.text("网页控件已过期", "Page controls expired")
        default:
            guard code.hasPrefix("ready:"), let count = Int(code.dropFirst(6)), (0...64).contains(count) else {
                return nil
            }
            return L10n.text("插件可用 · \(count) 个网页控件", "Extension ready · \(count) page controls")
        }
    }

    package func observedApp(_ app: String, webStatus: String? = nil) {
        let label = browserStatus(webStatus)
        let status = label.map { app + " · " + $0 } ?? app
        if let previous = chat.entries.last, previous.commandID == chat.commandID,
            previous.text == "desktop_context", previous.status == status
        {
            browser = label.map { (app, previous.id, $0) }
            return
        }
        let id = chat.begin("desktop_context")
        chat.end(id, status: status, state: .observed, activity: .observation, milliseconds: nil, outputSummary: status)
        browser = label.map { (app, id, $0) }
        lastStep = id
    }

    package func updateBrowser(_ context: SkydiveScreenContext?) {
        guard let context, let label = browserStatus(context.webStatus) else {
            browser = nil
            return
        }
        guard let browser, browser.app == context.app else {
            observedApp(context.app, webStatus: context.webStatus)
            return
        }
        guard browser.status != label else { return }
        self.browser?.status = label
        chat.updateContext(browser.row, status: context.app + " · " + label)
    }

    /// The plan spans its own snapshot and input rows. Keep its progress
    /// separate from the slot occupied by the current desktop call.
    package func updatePlan(_ id: UUID, _ event: SkydivePlanProgress) {
        switch event {
        case .started(let arguments):
            guard plan == nil else { return }
            complete(L10n.text("已返回", "Returned"))
            let row = chat.begin("desktop_plan", arguments: arguments)
            plan = (id, row, .now, [])
            lastStep = row
        case .step(let number, let operation):
            guard var current = plan, current.id == id, number > 0, number <= current.path.count + 1 else { return }
            let line = "\(number). \(operation)"
            if number == current.path.count + 1 {
                current.path.append(line)
            } else {
                current.path[number - 1] = line
            }
            plan = current
            chat.showPlan(current.row, status: line, path: current.path.joined(separator: "\n"))
        case .finished(let failed):
            guard let current = plan, current.id == id else { return }
            let count = current.path.count
            let status =
                failed
                ? (count == 0
                    ? L10n.text("未执行", "Not executed") : L10n.text("停在第 \(count) 步", "Stopped at step \(count)"))
                : L10n.text("已返回", "Returned")
            chat.end(
                current.row, status: status, state: failed ? .failed : .completed,
                diagnostic: count == 0 ? nil : current.path.joined(separator: "\n"),
                milliseconds: Int((ContinuousClock.now - current.start) / .milliseconds(1)))
            plan = nil
        }
    }

    @discardableResult
    package func update(_ event: SkydiveCodexActivity) -> SkydiveLiveChat.Entry? {
        var receipt: SkydiveLiveChat.Entry?
        switch event.state {
        case .started:
            guard activities[event.id] == nil else { return nil }
            let row = chat.begin(event.tool.rawValue, arguments: event.arguments)
            activities[event.id] = (row, .now)
            lastStep = row
        case .returned, .failed:
            guard let entry = activities.removeValue(forKey: event.id) else { return nil }
            chat.supplyArguments(event.arguments, for: entry.row)
            let failed = event.state == .failed
            let search = event.tool == .search
            chat.end(
                entry.row, status: failed ? L10n.text("失败", "Failed") : L10n.text("已返回", "Returned"),
                state: failed ? .failed : (search ? .observed : .completed), activity: search ? .observation : .unknown,
                milliseconds: Int((ContinuousClock.now - entry.start) / .milliseconds(1)),
                outputSummary: event.outputSummary)
            receipt = chat.entries.last { $0.id == entry.row }
        }
        let latest = activities.values.max(by: { $0.start < $1.start })
        activeNativeTool = latest.flatMap { item in chat.entries.last(where: { $0.id == item.row })?.text }
        return receipt
    }

    package init(chat: SkydiveLiveChat) {
        self.chat = chat
    }

    package func begin(_ action: SkydiveAction) {
        // The helper separates the image binding from the arguments. Restore it
        // before the normal redaction boundary, even if validation later fails.
        var arguments = action.arguments ?? Data("{}".utf8)
        if let id = action.frameID, SkydiveActionPreview.validID(id), arguments.count <= 65_536,
            var fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any]
        {
            fields["frame_id"] = id
            if let data = try? JSONSerialization.data(withJSONObject: fields) { arguments = data }
        }
        begin(action.target, arguments: arguments)
    }

    package func begin(_ name: String, arguments: Data? = nil) {
        complete(L10n.text("已返回", "Returned"))
        phase = (chat.begin(name, arguments: arguments.flatMap(SkydiveToolArguments.preview)), name, .now)
    }

    /// Keep only the numeric xy from the actual MCP request, never a copy of
    /// the wire payload. Window-relative and semantic targets have no screen xy.
    package func requestedClicks(_ name: String, arguments: Data) {
        guard name == "desktop_mouse_click" || name == "desktop_batch",
            let phase, phase.name == name, let row = chat.entries.last(where: { $0.id == phase.id }),
            row.state == .running, arguments.count <= 65_536,
            let fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any]
        else { return }
        func point(_ args: [String: Any]) -> String? {
            guard args["window_xy"] == nil, args["window_id"] == nil, let xy = args["xy"] as? String else { return nil }
            let parts = xy.split(separator: ",", omittingEmptySubsequences: false)
            guard parts.count == 2, let x = Double(parts[0].trimmingCharacters(in: .whitespaces)),
                let y = Double(parts[1].trimmingCharacters(in: .whitespaces)), x.isFinite, y.isFinite
            else { return nil }
            return "\(x), \(y)"
        }
        if name == "desktop_mouse_click" {
            row.requestedScreenPoints = point(fields)
        } else if let batch = fields["commands_json"] as? String,
            let steps = try? JSONSerialization.jsonObject(with: Data(batch.utf8)) as? [[String: Any]], steps.count <= 64
        {
            let clicks = steps.enumerated().compactMap { index, step -> String? in
                guard step["command"] as? String == "mouse-click", let args = step["args"] as? [String: Any],
                    let xy = point(args)
                else { return nil }
                return "#\(index + 1)  \(xy)"
            }
            if !clicks.isEmpty { row.requestedScreenPoints = clicks.joined(separator: "\n") }
        }
    }

    @discardableResult
    package func completeAction(_ result: SkydiveOutcome, observerRead: Bool = false) -> SkydiveLiveChat.Entry? {
        guard let phase else { return nil }
        let read = SkydiveAction.readOnlyTools.contains(phase.name)
        let batch = phase.name == "desktop_batch"
        if !read { pendingTyping = nil }
        switch result {
        case .inputObserved:
            if let pendingTyping, phase.name == "desktop_snapshot" { chat.confirmTyping(pendingTyping) }
            pendingTyping = nil
            complete(L10n.text("输入框内容已核实", "Field content verified"), state: .observed, activity: .observation)
        case .partialGesture(let completed, _, let total):
            complete(
                L10n.text(
                    "拖动中断，已下发 \(completed)/\(total) 段", "Drag interrupted, \(completed)/\(total) paths dispatched"),
                state: .dispatched, activity: .action,
                diagnostic: L10n.text("鼠标已释放，需要重新核对窗口。", "Button released. The window needs another check."))
        case .interruptedBatch(let completed, let total):
            complete(
                L10n.text(
                    "批次中断，已下发 \(completed)/\(total) 步", "Batch interrupted, \(completed)/\(total) steps dispatched"),
                state: .dispatched, activity: .action,
                diagnostic: L10n.text("下一步拖动中断，鼠标已释放。", "The next drag was interrupted. Mouse released."))
        case .partialInput(let confirmed, _):
            pendingTyping = phase.id
            complete(
                confirmed == nil
                    ? L10n.text("输入内容不符", "Field value differed")
                    : L10n.text("输入中断，待核实", "Typing stopped, checking text"), state: .dispatched, activity: .action,
                diagnostic: L10n.text("工具未能确认完整文字。", "The tool could not confirm the full text."))
        case .verified(let text):
            // A permissions call can either check or request.
            let receipt = batch ? SkydiveToolDiagnostic.Batch(text) : nil
            if observerRead && phase.name == "desktop_snapshot" {
                complete(L10n.text("使用实时画面", "Live preview"), state: .observed, activity: .frame)
            } else if read || receipt?.observedOnly == true {
                complete(L10n.text("已查看", "Observed"), state: .observed, activity: .observation)
            } else if let issue = receipt?.issue {
                complete(L10n.text("未全部执行", "Not fully executed"), state: .notExecuted, diagnostic: issue)
            } else if phase.name == "desktop_permissions" || (batch && receipt == nil) {
                complete(L10n.text("已返回", "Returned"), activity: .unknown)
            } else {
                complete(L10n.text("已执行", "Executed"), activity: .action)
            }
        case .retryableObservation(let reason) where phase.name == "desktop_screenshot":
            complete(
                L10n.text("无可用图像", "No image available"), state: .noResult, activity: .observation,
                diagnostic: SkydiveToolDiagnostic.explain(reason, tool: phase.name))
        case .retryableObservation where read:
            complete(L10n.text("未找到可用结果", "No usable result"), state: .noResult, activity: .observation)
        case .blocked(let reason), .retryableObservation(let reason):
            // Screenshot exports are actions. A rejected preview only tried to read.
            let preview = phase.name == "desktop_screenshot" && reason.hasPrefix("PREVIEW_")
            complete(
                read || preview ? L10n.text("读取失败", "Read failed") : L10n.text("未执行", "Not executed"),
                state: read || preview ? .failed : .notExecuted, activity: preview ? .observation : nil,
                diagnostic: SkydiveToolDiagnostic.explain(reason, tool: phase.name))
        case .focusOnly:
            complete(
                L10n.text("尚未输入", "No input"), state: .notExecuted,
                diagnostic: phase.name == "desktop_type"
                    ? L10n.text("未能确认输入焦点，未发送文字。", "Keyboard focus was not confirmed. No text was sent.")
                    : L10n.text("已请求切换焦点，尚未确认目标窗口。", "Focus was requested but the target window was not confirmed."))
        case .delivered(let text):
            let issue = batch ? SkydiveToolDiagnostic.Batch(text)?.issue : nil
            complete(
                issue == nil
                    ? L10n.text("已下发，效果待核实", "Dispatched, effect unverified")
                    : L10n.text("部分执行", "Partially executed"),
                state: .dispatched, activity: .action, diagnostic: issue)
        case .uncertain(let text):
            if phase.name == "desktop_type" { pendingTyping = phase.id }
            let issue = SkydiveToolDiagnostic.reason(text) ?? (batch ? SkydiveToolDiagnostic.Batch(text)?.issue : nil)
            complete(
                L10n.text("送达情况未知", "Delivery unknown"), state: .uncertain,
                diagnostic: issue
                    ?? L10n.text("工具未能确认操作是否送达。", "The tool could not confirm whether the action was delivered."))
        case .screenshot:
            complete(L10n.text("已截取一次", "Captured once"), state: .observed, activity: .observation)
        }
        let receipt = chat.entries.last { $0.id == phase.id }
        receipt?.receive(result)
        return receipt
    }

    package func finish(_ text: String, failed: Bool = false) {
        if let plan { updatePlan(plan.id, .finished(failed: true)) }
        for item in activities.values {
            chat.end(item.row, status: L10n.text("未核实", "Unverified"), state: .uncertain, milliseconds: nil)
        }
        activities.removeAll()
        activeNativeTool = nil
        complete(
            failed ? L10n.text("失败", "Failed") : L10n.text("已返回", "Returned"), state: failed ? .failed : .completed)
        if failed, let lastStep { chat.markTaskFailed(at: lastStep) }
        chat.reply(text == "—" ? "" : text)
    }

    private func complete(
        _ status: String, state: SkydiveLiveChat.Entry.State = .completed,
        activity: SkydiveLiveChat.Entry.Activity? = nil, diagnostic: String? = nil
    ) {
        guard let phase else { return }
        lastStep = phase.id
        chat.end(
            phase.id, status: status, state: state, activity: activity, diagnostic: diagnostic,
            milliseconds: Int((ContinuousClock.now - phase.start) / .milliseconds(1)))
        self.phase = nil
    }
}

extension SkydiveCodexActivity {
    fileprivate var outputSummary: String? {
        switch (tool, receipt) {
        case (.shell, .shell(let termination, let bytes, let truncated)):
            let status =
                switch termination {
                case .exit(let code): L10n.text("退出码 \(code)", "Exit code \(code)")
                case .signal(let signal): L10n.text("终止信号 \(signal)", "Signal \(signal)")
                case .timeout: L10n.text("执行超时", "Timed out")
                }
            let count = L10n.text("返回 \(bytes) 字节", bytes == 1 ? "1 byte returned" : "\(bytes) bytes returned")
            return status + " · " + count + (truncated ? L10n.text(" · 输出已截断", " · Output truncated") : "")
        case (.shell, nil) where state == .failed:
            return L10n.text("未收到有效的命令退出状态。", "No valid command exit status was received.")
        case (.search, .search(let sources)):
            if let sources, sources > 0 {
                return L10n.text(
                    "返回了 \(sources) 个来源。", sources == 1 ? "Returned 1 source." : "Returned \(sources) sources.")
            }
            return L10n.text("服务商未返回可展示的来源。", "The provider returned no sources to display.")
        case (.search, nil) where state == .failed:
            return L10n.text("未收到搜索结果。", "No search result was received.")
        default: return nil
        }
    }
}
