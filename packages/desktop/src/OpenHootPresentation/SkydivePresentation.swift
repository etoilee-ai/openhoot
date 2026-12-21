import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

extension SkydiveNotice {
    package static func display(_ text: String, language: AppLanguage = AppPreferences.language()) -> String {
        guard language == .chinese, let notice = SkydiveNotice(rawValue: text) else { return text }
        switch notice {
        case .incompleteScreenshot: return "截图传输不完整"
        case .unconfirmedFollowUp: return "无法确认补充指令是否送达，已停止"
        case .repeatRequest: return "请重新说完整指令"
        case .stopped: return "已停下，继续监听"
        case .following: return "我会跟着你说的内容更新当前窗口。说“停一下”即可结束。"
        case .usageLimit: return "ChatGPT 订阅共享额度已用完，请查看用量或等待额度重置。"
        case .codexSignIn: return "请在 Skydive 设置中登录 ChatGPT。"
        case .modelUnavailable: return "当前模型或推理强度不可用。"
        case .invalidResponse: return "模型回复或工具调用格式异常，无法解析。"
        case .requestRejected: return "服务商拒绝了此次请求，请检查模型和工具支持情况。"
        case .codexUnavailable: return "ChatGPT 不可用，请检查连接"
        case .routerCredits: return "OpenRouter 拒绝了请求，请检查账户余额和密钥消费限额。"
        case .routerRateLimit: return "OpenRouter 请求过于频繁，请稍后再试。"
        case .routerKey: return "请检查 Skydive 设置中的 OpenRouter 密钥及其权限。"
        case .routerUnavailable: return "OpenRouter 暂时不可用，请检查网络或稍后重试。"
        case .failed: return "指令未完成"
        case .checkingCorrection: return "正在核对补充要求"
        case .checkingResult: return "正在核对结果和要求是否一致"
        case .checkingAction: return "正在确认已执行的部分"
        case .unconfirmedText: return "无法确认文字是否已写入原输入框，已停止以免重复输入。"
        case .noEvidence: return "未获得能确认目标达成的新证据"
        case .unconfirmedInput: return "未能核实上一步的结果，已停止以免重复操作"
        case .unconfirmedRequirements: return "未能确认结果符合最新要求"
        case .newApproach: return "正在换一种方法继续"
        case .screenshotsOff: return "截图已关闭"
        }
    }
}

extension SkydiveReasoningEffort {
    package var title: AppText {
        switch self {
        case .none: AppText("无", "None")
        case .low: AppText("低", "Low")
        case .medium: AppText("中", "Medium")
        case .high: AppText("高", "High")
        case .xhigh: AppText("极高", "Extra high")
        }
    }
}

/// Preferences may survive a launch. An open microphone or an outstanding command never does.
@MainActor @Observable
package final class SkydivePresentation {
    package let chat = SkydiveLiveChat()
    package let history = SkydiveChatHistory()
    @ObservationIgnored package var learning = SkydiveSessionLearning()

    package func beginSession(_ id: UUID) {
        guard !active else { return }
        learning = SkydiveSessionLearning()
        history.begin(id, provider: usesOpenRouter ? .openRouter : .codex, selection: codexSelection, chat: chat)
        phase = .preparing
    }

    package enum Interruption: Equatable, Sendable {
        case escape, control, superseded, vision

        package var message: String {
            switch self {
            case .escape: L10n.text("Esc 中断了当前指令", "Esc stopped the command")
            case .control: L10n.text("已选择取消当前指令", "Command stopped via Cancel")
            case .superseded: L10n.text("新指令替代了上一条指令", "A new command replaced the previous one")
            case .vision: L10n.text("视觉设置更改，指令已停止", "Vision settings changed. Command stopped.")
            }
        }
    }

    package enum Phase: Equatable {
        case off, preparing, listening, understanding, acting, codex

        package var title: String {
            switch self {
            case .off: L10n.text("未在监听", "Not listening")
            case .preparing: L10n.text("正在准备", "Preparing")
            case .listening: L10n.text("正在听", "Listening")
            case .understanding: L10n.text("正在理解指令", "Understanding")
            case .acting: L10n.text("正在操作", "Acting")
            case .codex: L10n.text("正在使用 ChatGPT", "Using ChatGPT")
            }
        }
    }

    package private(set) var enabled = false
    package private(set) var usesOpenRouter = false
    @ObservationIgnored private var alternateSelection = SkydiveCodexSelection()
    @ObservationIgnored private var alternateFast = true
    // Keep the user’s preference when switching through a model with no Fast tier.
    @ObservationIgnored private var preferredFast = true
    package private(set) var codexSelection = SkydiveCodexSelection()
    package var reasoningEffort: SkydiveReasoningEffort { codexSelection.effort }
    package private(set) var sharesWindowLabels = true
    package private(set) var codexVisionEnabled = true
    package var usesCodexVision: Bool { screenshotsEnabled && codexVisionEnabled }
    package private(set) var liveWindowEnabled = true
    package var usesLiveWindow: Bool { screenshotsEnabled && liveWindowEnabled }
    private var nativeWindowSharingEnabled = true
    package var canShareNativeWindow: Bool { usesLiveWindow && usesCodexVision }
    package var sharesNativeWindow: Bool { canShareNativeWindow && nativeWindowSharingEnabled }
    package private(set) var screenshotsEnabled = true
    package var codexReady: Bool?
    package var codexIssue: SkydiveCodexIssue?
    package func failureText(_ message: String) -> AppText {
        let text: String
        switch SkydiveNotice(rawValue: message) {
        case .usageLimit where usesOpenRouter: text = SkydiveNotice.routerCredits.rawValue
        case .codexSignIn where usesOpenRouter: text = SkydiveNotice.routerKey.rawValue
        case .codexUnavailable where usesOpenRouter: text = SkydiveNotice.routerUnavailable.rawValue
        default: text = message
        }
        return AppText(SkydiveNotice.display(text, language: .chinese), text)
    }

    package var codexProblem: AppText {
        if let notice = codexIssue?.failureNotice { return failureText(notice.rawValue) }
        switch codexIssue {
        case .installation, .signIn: return failureText(SkydiveNotice.codexSignIn.rawValue)
        case .invalidResponse: return failureText(SkydiveNotice.invalidResponse.rawValue)
        case .rejected: return failureText(SkydiveNotice.requestRejected.rawValue)
        case .model:
            return AppText(
                "无法使用所选的 \(codexSelection.title) 和推理强度（\(reasoningEffort.title.chinese)）。",
                "\(codexSelection.title) is unavailable with \(reasoningEffort.title.english) reasoning effort.")
        case .isolation:
            return AppText("无法确认 Skydive 的权限或工具配置。", "Couldn’t verify Skydive permissions or tools.")
        default:
            if usesOpenRouter { return failureText(SkydiveNotice.routerUnavailable.rawValue) }
            return AppText("无法连接 ChatGPT，请检查网络。", "Couldn’t connect to ChatGPT. Check your connection.")
        }
    }
    package var microphoneActive = false
    /// A clarification belongs to the session, independent of the short-lived result timer.
    package var question: String? {
        didSet {
            questionTimer?.cancel()
            questionTimer = nil
        }
    }
    /// Only a model or tool name goes here. In particular, a command's target is private.
    package private(set) var operation: String?
    /// A native turn can resume after several desktop calls without a new inference event.
    private var codexModel: String?
    private var streamedReply: String?
    private var taskText: String?
    /// Only the latest public note is eligible. An older objective must not
    /// reappear when a finding expires or the next action starts.
    private enum PublicNote {
        case goal(String, inChat: Bool)
        case summary(String)
    }
    private var note: PublicNote? {
        didSet {
            noteTimer?.cancel()
            noteTimer = nil
        }
    }
    private var planStep: Int?
    private var checkpoint: String?
    @ObservationIgnored package private(set) var activeCall: UUID?
    /// A localized action label, never a tool argument or intermediate model output.
    package var actionLabel: String?
    package var phase: Phase = .off {
        didSet {
            guard oldValue != phase else { return }
            checkpoint = nil
            actionLabel = nil
            if isThinking { note = nil }
            if phase != .acting {
                operation = nil
                activeCall = nil
                if phase != .codex {
                    codexModel = nil
                    streamedReply = nil
                }
            }
            if phase == .off || phase == .listening || phase == .preparing {
                note = nil
                planStep = nil
                commandSpeech = nil
                chat.commandID = nil
            }
            if phase == .off {
                taskText = nil
                restoringSpeech = false
                history.finish(chat: chat)
                learning = SkydiveSessionLearning()
                chat.clear()
                previousSpeech = nil
                microphoneActive = false
                detail = nil
                question = nil
            } else if phase != .listening, resultTimer != nil {
                detail = nil
            }
        }
    }
    package var detail: String? {
        didSet {
            resultTimer?.cancel()
            resultTimer = nil
            if detail == nil { resultFailed = false }
        }
    }
    package private(set) var resultFailed = false
    package var active: Bool { phase != .off }
    package var canCancel: Bool {
        switch phase {
        case .understanding, .acting, .codex: true
        case .listening: question != nil
        default: false
        }
    }
    package var restoringSpeech = false
    package var status: String {
        guard enabled else { return L10n.text("未启用", "Disabled") }
        if restoringSpeech { return L10n.text("正在恢复语音", "Restoring speech") }
        return phaseTitle
    }

    package var phaseTitle: String {
        if phase == .codex && usesOpenRouter { return L10n.text("正在使用 OpenRouter", "Using OpenRouter") }
        return phase.title
    }

    /// A new command can begin between two transcript events. Never fall back to its predecessor.
    private var previousSpeech: UUID?
    private var commandSpeech: SkydiveLiveChat.Entry?
    package var currentSpeech: SkydiveLiveChat.Entry? {
        if let commandSpeech { return commandSpeech }
        guard let user = chat.entries.last(where: { $0.kind == .user }) else { return nil }
        if user.state == .running { return phase == .listening ? user : nil }
        guard user.state == .completed, user.id != previousSpeech else { return nil }
        return user
    }

    /// The next utterance can arrive before the previous assistant row finishes.
    package var speaking: String? {
        guard active, phase != .preparing else { return nil }
        return chat.draftText ?? (chat.hearing ? L10n.text("正在听…", "Listening…") : nil)
    }

    package var streamedCaption: String? {
        guard phase == .codex, let codexModel, operation == codexModel else { return nil }
        if let streamedReply { return streamedReply }
        if case .summary(let text) = note { return text }
        return nil
    }

    package var isThinking: Bool {
        if case .summary = note { return true }
        return false
    }

    package var chatCaption: String? {
        if case .goal(_, true) = note { return nil }
        return isThinking ? streamedCaption : stage
    }

    package var stage: String? {
        guard phase == .acting || phase == .codex, streamedCaption == nil else { return nil }
        let title: String
        if case .goal(let text, _) = note {
            title = text
        } else if planStep != nil, phase == .acting, activeCall != nil, let operation {
            title = actionLabel ?? Self.toolLabels(operation).active
        } else {
            return nil
        }
        guard let planStep else { return title }
        return L10n.text("第 \(planStep) 步", "Step \(planStep)") + " · " + title
    }

    /// Keep the owning utterance independent of new (possibly queued) speech.
    package var islandTask: String? {
        guard active, phase != .preparing, let taskText,
            phase != .listening || detail != nil || question != nil
        else { return nil }
        return speaking ?? taskText
    }

    package var line: String? { speaking ?? activityLine }

    package var activityLine: String? {
        guard active else { return nil }
        if phase == .listening && restoringSpeech { return status }
        if let streamedCaption { return streamedCaption }
        if let stage { return stage }
        if let checkpoint { return checkpoint }
        if phase == .acting, let actionLabel { return actionLabel }
        if let operation {
            if phase == .acting || (phase == .codex && operation != codexModel) {
                return Self.toolLabels(operation).active
            }
            return L10n.text("正在判断下一步", "Planning the next step")
        }
        if phase == .listening, detail == nil, let question, !question.isEmpty { return question }
        guard let detail, !detail.isEmpty else { return phaseTitle }
        if phase == .listening { return detail }
        return "\(phaseTitle) · \(detail)"
    }

    /// Live chat retains exact tool names. The island describes the activity without arguments.
    private static func toolLabels(_ name: String) -> (active: String, subject: String) {
        switch name {
        case "Shell": (L10n.text("正在运行命令", "Running a command"), L10n.text("本地命令", "Command"))
        case "web_search": (L10n.text("正在搜索网页", "Searching the web"), L10n.text("网页搜索", "Web search"))
        case "desktop_launch": (L10n.text("正在打开应用", "Opening an app"), L10n.text("打开应用", "App launch"))
        case "desktop_focus_window": (L10n.text("正在切换窗口", "Switching windows"), L10n.text("切换窗口", "Window switch"))
        case "desktop_find": (L10n.text("正在查找控件", "Finding controls"), L10n.text("查找控件", "Control search"))
        case "desktop_get", "desktop_is":
            (L10n.text("正在查看控件", "Checking a control"), L10n.text("控件信息", "Control details"))
        case "desktop_snapshot": (L10n.text("正在查看窗口", "Checking windows"), L10n.text("窗口内容", "Window contents"))
        case "desktop_list_windows": (L10n.text("正在查看窗口", "Checking windows"), L10n.text("窗口列表", "Window list"))
        case "desktop_screenshot": (L10n.text("正在查看屏幕", "Checking the screen"), L10n.text("屏幕画面", "Screen image"))
        case "desktop_click", "desktop_mouse_click", "desktop_double_click", "desktop_triple_click",
            "desktop_right_click":
            (L10n.text("正在点按", "Clicking"), L10n.text("点按", "Click"))
        case "desktop_mouse_move": (L10n.text("正在移动指针", "Moving the pointer"), L10n.text("移动指针", "Pointer movement"))
        case "desktop_scroll", "desktop_mouse_wheel": (L10n.text("正在滚动", "Scrolling"), L10n.text("滚动", "Scroll"))
        case "desktop_type", "desktop_set_value": (L10n.text("正在输入", "Typing"), L10n.text("文字输入", "Text input"))
        case "desktop_press", "desktop_key_down", "desktop_key_up":
            (L10n.text("正在按键", "Pressing a key"), L10n.text("按键", "Key input"))
        case SkydiveKeyHold.name: (L10n.text("正在按住方向键", "Holding arrow keys"), L10n.text("方向键", "Arrow keys"))
        case "desktop_drag": (L10n.text("正在拖动", "Dragging"), L10n.text("拖动", "Drag"))
        case "desktop_batch": (L10n.text("正在执行多步操作", "Running actions"), L10n.text("组合操作", "Action sequence"))
        default:
            (
                SkydiveAction.readOnlyTools.contains(name) ? L10n.text("正在查看", "Inspecting") : Phase.acting.title,
                L10n.text("上一步", "Last step")
            )
        }
    }

    package var toggleTitle: String {
        active ? L10n.text("停止监听", "Stop Listening") : L10n.text("开始监听", "Start Listening")
    }

    @ObservationIgnored private var noteTimer: Task<Void, Never>?
    @ObservationIgnored private var resultTimer: Task<Void, Never>?
    @ObservationIgnored private var questionTimer: Task<Void, Never>?
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored package var onToggle: (() -> Void)?
    @ObservationIgnored package var onPrepare: (() -> Void)?
    @ObservationIgnored package var onStop: (() -> Void)?
    @ObservationIgnored package var onCancel: (() -> Void)?
    @ObservationIgnored package var onEnabled: ((Bool) -> Void)?
    @ObservationIgnored package var onVisionChange: (() -> Void)?

    package func load(from defaults: UserDefaults, openRouter: Bool = false) {
        self.defaults = defaults
        history.loadPreferences(from: defaults)
        enabled = AppPreferences.skydiveEnabled(in: defaults)
        preferredFast = defaults.object(forKey: AppPreferences.skydivePreferredFastKey) as? Bool ?? true
        codexSelection = .init(
            model: defaults.string(forKey: AppPreferences.skydiveCodexModelKey),
            effort: defaults.string(forKey: AppPreferences.skydiveCodexEffortKey)
                .flatMap(SkydiveReasoningEffort.init(rawValue:)) ?? .none,
            fast: defaults.object(forKey: AppPreferences.skydiveCodexFastKey) as? Bool)
        usesOpenRouter = false
        alternateSelection = .init()
        alternateFast = true
        if openRouter { swapProvider() }
        sharesWindowLabels = defaults.object(forKey: AppPreferences.skydiveWindowLabelsKey) as? Bool ?? true
        codexVisionEnabled = AppPreferences.skydiveCodexPreviewsEnabled(in: defaults)
        liveWindowEnabled = defaults.object(forKey: AppPreferences.skydiveLiveWindowKey) as? Bool ?? true
        nativeWindowSharingEnabled =
            defaults.object(forKey: AppPreferences.skydiveShareNativeWindowKey) as? Bool ?? true
        screenshotsEnabled = AppPreferences.skydiveScreenshotsEnabled(in: defaults)
    }

    package func setNativeWindowSharingEnabled(_ value: Bool) {
        guard value != nativeWindowSharingEnabled, !value || canShareNativeWindow else { return }
        if active { onStop?() }
        nativeWindowSharingEnabled = value
        defaults?.set(value, forKey: AppPreferences.skydiveShareNativeWindowKey)
    }

    package func setLiveWindowEnabled(_ value: Bool) {
        guard value != liveWindowEnabled else { return }
        if active && usesCodexVision { onStop?() }
        liveWindowEnabled = value
        defaults?.set(value, forKey: AppPreferences.skydiveLiveWindowKey)
        onVisionChange?()
    }

    package func setScreenshotsEnabled(_ value: Bool) {
        guard value != screenshotsEnabled else { return }
        if active && codexVisionEnabled { onStop?() }
        screenshotsEnabled = value
        defaults?.set(value, forKey: AppPreferences.skydiveScreenshotsKey)
        onVisionChange?()
    }

    package func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        if !value { onStop?() }
        enabled = value
        codexReady = nil
        codexIssue = nil
        if value { defaults?.set(true, forKey: AppPreferences.skydiveCodexKey) }
        defaults?.set(value, forKey: AppPreferences.skydiveEnabledKey)
        onEnabled?(value)
        if value { onPrepare?() }
    }

    package static func supportsModel(_ option: IntentModelOption) -> Bool {
        option.id != "default" && !option.id.isEmpty && option.supportsImages != false
            && !SkydiveReasoningEffort.available(for: option).isEmpty
    }

    package func setOpenRouter(_ value: Bool) {
        guard !active, value != usesOpenRouter else { return }
        swapProvider()
        codexReady = nil
        codexIssue = nil
        if enabled { onPrepare?() }
    }

    private func swapProvider() {
        usesOpenRouter.toggle()
        (codexSelection, alternateSelection) = (alternateSelection, codexSelection)
        (preferredFast, alternateFast) = (alternateFast, preferredFast)
    }

    package func setCodexModel(_ option: IntentModelOption) {
        guard !usesOpenRouter, Self.supportsModel(option) else { return }
        let available = SkydiveReasoningEffort.available(for: option)
        guard let effort = available.contains(reasoningEffort) ? reasoningEffort : available.first else { return }
        applyCodex(.init(model: option.id, effort: effort, fast: preferredFast && option.supportsFast == true))
    }

    package func setFast(_ value: Bool) {
        guard !active, value != codexSelection.fast else { return }
        preferredFast = value
        if !usesOpenRouter {
            defaults?.set(value, forKey: AppPreferences.skydivePreferredFastKey)
        }
        applyCodex(.init(model: codexSelection.model, effort: reasoningEffort, fast: value))
    }

    package func setReasoningEffort(_ value: SkydiveReasoningEffort) {
        applyCodex(.init(model: codexSelection.model, effort: value, fast: codexSelection.fast))
    }

    private func applyCodex(_ value: SkydiveCodexSelection) {
        guard !active, value != codexSelection else { return }
        codexSelection = value
        if !usesOpenRouter {
            defaults?.set(value.model, forKey: AppPreferences.skydiveCodexModelKey)
            defaults?.set(value.fast, forKey: AppPreferences.skydiveCodexFastKey)
            defaults?.set(value.effort.rawValue, forKey: AppPreferences.skydiveCodexEffortKey)
        }
        codexReady = nil
        codexIssue = nil
        if enabled { onPrepare?() }
    }

    package func setWindowLabelsEnabled(_ value: Bool) {
        guard value != sharesWindowLabels else { return }
        if active { onStop?() }
        sharesWindowLabels = value
        defaults?.set(value, forKey: AppPreferences.skydiveWindowLabelsKey)
    }

    package func setCodexVisionEnabled(_ value: Bool) {
        guard value != codexVisionEnabled, !value || screenshotsEnabled else { return }
        if active { onStop?() }
        codexVisionEnabled = value
        defaults?.set(value, forKey: AppPreferences.skydiveCodexPreviewKey)
    }

    package func prepareRequest(_ id: UUID, catalog: Data) -> SkydiveRequest {
        .prepare(
            id, catalog: catalog, screenshots: screenshotsEnabled, codexVision: usesCodexVision,
            effort: reasoningEffort, model: codexSelection.model, fast: codexSelection.fast
        )
    }

    package func startRequest(_ id: UUID, catalog: Data, directVisionEnabled: Bool = false)
        -> SkydiveRequest
    {
        .start(
            id, catalog: catalog, screenshots: screenshotsEnabled, codexVision: usesCodexVision,
            windowLabels: sharesWindowLabels, effort: reasoningEffort, model: codexSelection.model,
            fast: codexSelection.fast, memory: Data(),
            directVision: directVisionEnabled && usesCodexVision && usesLiveWindow ? true : nil)
    }

    package func interrupt(_ reason: Interruption) {
        guard active else { return }
        chat.cancel(preservingDraft: reason == .superseded, notice: reason.message)
    }

    package func resetStatus() {
        taskText = nil
        note = nil
        planStep = nil
        checkpoint = nil
        commandSpeech = nil
        previousSpeech = chat.entries.last(where: { $0.kind == .user && $0.state != .running })?.id
        question = nil
        detail = nil
        codexModel = nil
        streamedReply = nil
        operation = nil
        activeCall = nil
        actionLabel = nil
    }

    package func speechBegan() {
        if phase == .listening { resetStatus() }
        chat.speechBegan()
    }

    package func transcribing(_ text: String) {
        if phase == .listening && !text.isEmpty && (detail != nil || question != nil) { resetStatus() }
        chat.transcribing(text)
    }

    package func transcribed(_ text: String) {
        guard !text.isEmpty else { return }
        if phase == .listening && (detail != nil || question != nil) { resetStatus() }
        chat.recognized(text, replacingPending: phase == .listening)
    }

    /// Acknowledgements can trail the next draft. Ongoing dictation may join several endpoints.
    package func associateSpeech(_ text: String) {
        taskText = text.isEmpty ? nil : text
        note = nil
        planStep = nil
        checkpoint = nil
        streamedReply = nil
        if let row = chat.associateSpeech(text) {
            commandSpeech = row
        } else if commandSpeech?.text != text {
            commandSpeech = nil
        }
    }

    package func speechMissed() {
        let notice = L10n.text("没听清，未执行。", "Didn’t catch that. Nothing ran.")
        chat.speechMissed(notice)
        if phase == .listening {
            resetStatus()
            showResult(notice)
        }
    }

    package func missingTranscript() {
        let text = L10n.text(
            "检测到声音，但没有收到转写。正在恢复语音识别。",
            "Sound detected without a transcript. Restarting speech recognition.")
        chat.speechMissed(text)
        if phase == .listening {
            resetStatus()
            showResult(text, failed: true)
        }
    }

    package func showInference(_ model: String) {
        guard active, phase != .listening else { return }
        // A proposed reply can be superseded by verification on the same command.
        // Remove just that draft, preserving speech and completed tool rows.
        chat.responding("")
        note = nil
        planStep = nil
        // A verification pass on this command still owns the last receipt.
        if codexModel != model { checkpoint = nil }
        phase = .codex
        codexModel = model
        streamedReply = nil
        operation = model
        activeCall = nil
    }

    package func showNativeTool(_ name: String?, receipt: SkydiveLiveChat.Entry? = nil) {
        guard phase == .codex, let codexModel else { return }
        if name != nil {
            streamedReply = nil
            if isThinking { note = nil }
        }
        operation = name ?? codexModel
        showReceipt(name == nil ? receipt : nil)
    }

    /// The helper sends only short, public progress. Never read arguments,
    /// private reasoning, or tool output to construct the island caption.
    package func showProgress(_ text: String, for lifetime: Duration = .seconds(4)) {
        // A local condition can resolve before the model starts or while its reply is streaming.
        if text.hasPrefix("[") {
            guard phase == .codex || phase == .acting || phase == .understanding, chat.commandID != nil,
                let milestone = SkydiveLiveChat.Entry.Activity.milestone(text)
            else { return }
            chat.archiveStrategy(milestone.label, activity: milestone.activity)
            if streamedReply == nil { showNote(.goal(milestone.label, inChat: true), for: lifetime) }
            return
        }
        guard phase == .codex || phase == .acting, codexModel != nil, streamedReply == nil else { return }
        // Visual control has handed the task back. Keep the actual receipt visible.
        if text.isEmpty {
            if case .goal = note { note = nil }
            return
        }
        guard let label = publicCaption(text) else { return }
        let goal = String(label.prefix(120))
        chat.archiveStrategy(goal)
        showNote(.goal(goal, inChat: false), for: lifetime)
    }

    /// Drop an echo of the first line or a bare phase label. A finding
    /// containing the same words plus specific information remains eligible.
    private func publicCaption(_ text: String) -> String? {
        let label = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        func key(_ value: String) -> String {
            value.trimmingCharacters(in: .punctuationCharacters.union(.whitespacesAndNewlines)).lowercased()
        }
        let normalized = key(label)
        guard !normalized.isEmpty, normalized != taskText.map(key),
            normalized.wholeMatch(of: #/(?:preview|review|check|verify)(?:ing)?(?: the)? results?/#) == nil,
            normalized.wholeMatch(of: #/(?:正在)?(?:预览|检查|核对|查看)(?:操作)?结果/#) == nil
        else { return nil }
        for notice in [SkydiveNotice.checkingResult, .checkingAction] {
            if normalized == key(notice.rawValue)
                || normalized == key(SkydiveNotice.display(notice.rawValue, language: .chinese))
            {
                return nil
            }
        }
        switch normalized {
        case "in progress", "planning the next step", "进行中", "正在判断下一步": return nil
        default: return label
        }
    }

    private func showNote(_ update: PublicNote, for lifetime: Duration) {
        note = update
        let deadline = ContinuousClock.now + lifetime
        noteTimer = Task { [weak self] in
            do { try await Task.sleep(until: deadline, clock: .continuous) } catch { return }
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }

    package func showPlanProgress(_ update: SkydivePlanProgress) {
        guard phase == .codex || phase == .acting || phase == .understanding else { return }
        switch update {
        case .started: planStep = nil
        case .step(let number, _): planStep = number
        case .finished:
            planStep = nil
            if case .goal = note { note = nil }
        }
    }

    /// Show the current public summary on the island and in Live Chat only
    /// while inference is active. Keep it out of conversation history.
    package func thinking(_ text: String, for lifetime: Duration = .seconds(4)) {
        guard phase == .codex, let codexModel, operation == codexModel, streamedReply == nil else { return }
        if text.isEmpty {
            if isThinking { note = nil }
            return
        }
        guard let summary = publicCaption(text) else { return }
        showNote(.summary(summary), for: lifetime)
    }

    /// Only Codex's decoded user-facing message is eligible for the island.
    package func responding(_ text: String) {
        guard active, phase != .listening, phase != .preparing else { return }
        chat.responding(text)
        if codexModel != nil {
            if !text.isEmpty {
                note = nil
                checkpoint = nil
            }
            streamedReply = text.isEmpty ? nil : text
        }
    }

    package func showAction(_ action: SkydiveAction, call: UUID) {
        guard active, phase != .listening else { return }
        checkpoint = nil
        streamedReply = nil
        phase = .acting
        activeCall = call
        actionLabel = nil
        operation = action.target
    }

    /// A tool may make several different MCP calls for one action.
    package func showTool(_ name: String, call: UUID) {
        guard activeCall == call, phase == .acting else { return }
        operation = name
        actionLabel = nil
    }

    package func endCall(_ call: UUID, nativeTool: String? = nil, receipt: SkydiveLiveChat.Entry? = nil) {
        guard activeCall == call else { return }
        activeCall = nil
        if let codexModel {
            phase = .codex
            operation = nativeTool ?? codexModel
        } else {
            actionLabel = L10n.text("等待结果", "Awaiting result")
        }
        if nativeTool == nil { showReceipt(receipt) }
    }

    /// Tool details stay in Live Chat. Keep an active goal readable across
    /// successful calls and explain a change of course if a step fails.
    private func showReceipt(_ receipt: SkydiveLiveChat.Entry?) {
        guard let receipt, receipt.kind == .step else {
            checkpoint = nil
            return
        }
        // Only a known tool kind and its structured disposition reach the
        // island. Status strings, arguments and diagnostics can contain data.
        let subject = Self.toolLabels(receipt.text).subject
        switch receipt.state {
        case .uncertain:
            note = nil
            checkpoint = subject + L10n.text(" · 送达情况未知", " · Delivery unknown")
        case .failed, .notExecuted, .noResult:
            note = nil
            let status =
                switch receipt.state {
                case .noResult: L10n.text("无可用结果", "No usable result")
                case .notExecuted:
                    receipt.text == "desktop_batch"
                        ? L10n.text("未全部执行", "Not fully executed") : L10n.text("未执行", "Not executed")
                default: L10n.text("失败", "Failed")
                }
            checkpoint = subject + " · " + status
        case .dispatched:
            if receipt.diagnostic != nil {
                note = nil
                checkpoint = subject + L10n.text(" · 未能确认完整操作", " · Not fully confirmed")
            } else if receipt.text == SkydiveKeyHold.name {
                checkpoint = L10n.text("已松开方向键，效果待核实", "Arrow keys released · Effect unverified")
            } else {
                checkpoint = subject + L10n.text(" · 已下发，效果待核实", " · Sent, effect unverified")
            }
        case .observed:
            checkpoint = subject + L10n.text(" · 已返回", " · Returned")
        case .completed:
            checkpoint =
                subject
                + (receipt.activity == .action
                    ? L10n.text(" · 已执行", " · Executed") : L10n.text(" · 已返回", " · Returned"))
        case .running, .cancelled: checkpoint = nil
        }
    }

    package func showQuestion(_ text: String, seconds: Int) {
        guard phase == .listening, speaking == nil else { return }
        question = text
        questionTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.question = nil
        }
    }

    package func showResult(_ text: String, failed: Bool = false) {
        guard phase == .listening, speaking == nil else { return }
        detail = text
        resultFailed = failed
        resultTimer = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.detail = nil
        }
    }
}
