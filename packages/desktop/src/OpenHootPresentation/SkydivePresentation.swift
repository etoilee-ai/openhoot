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
        case .codexUnavailable: return "ChatGPT 不可用，请检查连接"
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
    package let learning = SkydiveLearningPreferences()

    package func beginSession(_ id: UUID) {
        guard !active else { return }
        history.begin(id, selection: codexSelection, chat: chat)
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
    // Keep the user’s preference when switching through a model with no Fast tier.
    @ObservationIgnored private var preferredFast = true
    package private(set) var codexSelection = SkydiveCodexSelection()
    package var reasoningEffort: SkydiveReasoningEffort { codexSelection.effort }
    package private(set) var usesCodexObserver = true
    private var codexSpeculationEnabled = true
    package var usesCodexSpeculation: Bool { usesCodexObserver && codexSpeculationEnabled }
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
    package var codexProblem: AppText {
        switch codexIssue {
        case .installation, .signIn: AppText("请在 Skydive 设置中登录 ChatGPT。", "Sign in to ChatGPT in Skydive settings.")
        case .model:
            AppText(
                "无法使用所选的 \(codexSelection.title) 和推理强度（\(reasoningEffort.title.chinese)）。",
                "\(codexSelection.title) is unavailable with \(reasoningEffort.title.english) reasoning effort.")
        case .isolation: AppText("无法确认 Skydive 的权限或工具配置。", "Couldn’t verify Skydive permissions or tools.")
        case .usageLimit:
            AppText(
                SkydiveNotice.display(SkydiveNotice.usageLimit.rawValue, language: .chinese),
                SkydiveNotice.usageLimit.rawValue)
        case .connection, nil: AppText("无法连接 ChatGPT，请检查网络。", "Couldn’t connect to ChatGPT. Check your connection.")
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
    private var thinkingSummary: String?
    private var taskText: String?
    private var toolResult: String? {
        didSet {
            toolTimer?.cancel()
            toolTimer = nil
        }
    }
    @ObservationIgnored private var toolTimer: Task<Void, Never>?
    @ObservationIgnored package private(set) var activeCall: UUID?
    /// A localized action label, never a tool argument or intermediate model output.
    package var actionLabel: String?
    package var phase: Phase = .off {
        didSet {
            guard oldValue != phase else { return }
            toolResult = nil
            actionLabel = nil
            thinkingSummary = nil
            if phase != .acting {
                operation = nil
                activeCall = nil
                if phase != .codex {
                    codexModel = nil
                    streamedReply = nil
                }
            }
            if phase == .off || phase == .listening {
                commandSpeech = nil
                chat.commandID = nil
            }
            if phase == .off {
                taskText = nil
                restoringSpeech = false
                history.finish(chat: chat)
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
        return streamedReply ?? thinkingSummary
    }

    package var isThinking: Bool { thinkingSummary != nil }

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
        if let toolResult { return toolResult }
        if phase == .acting, let actionLabel { return actionLabel }
        if let operation {
            if phase == .acting || (phase == .codex && operation != codexModel) {
                return Self.toolLabel(operation)
            }
            return "\(phase.title) · \(operation)"
        }
        if phase == .listening, detail == nil, let question, !question.isEmpty { return question }
        guard let detail, !detail.isEmpty else { return phase.title }
        if phase == .listening { return detail }
        return "\(phase.title) · \(detail)"
    }

    /// Live chat retains exact tool names. The island describes the activity without arguments.
    private static func toolLabel(_ name: String) -> String {
        switch name {
        case "Shell": L10n.text("正在运行命令", "Running a command")
        case "web_search": L10n.text("正在搜索网页", "Searching the web")
        case "desktop_launch": L10n.text("正在打开应用", "Opening an app")
        case "desktop_find": L10n.text("正在查找控件", "Finding controls")
        case "desktop_get", "desktop_is": L10n.text("正在查看控件", "Checking a control")
        case "desktop_snapshot", "desktop_list_windows": L10n.text("正在查看窗口", "Checking windows")
        case "desktop_screenshot": L10n.text("正在查看屏幕", "Checking the screen")
        case "desktop_click", "desktop_mouse_click", "desktop_double_click", "desktop_right_click":
            L10n.text("正在点按", "Clicking")
        case "desktop_type", "desktop_set_value": L10n.text("正在输入", "Typing")
        case SkydiveKeyHold.name: L10n.text("正在按住方向键", "Holding arrow keys")
        case "desktop_drag": L10n.text("正在拖动", "Dragging")
        case "desktop_batch": L10n.text("正在执行多步操作", "Running actions")
        default:
            SkydiveAction.readOnlyTools.contains(name) ? L10n.text("正在查看", "Inspecting") : Phase.acting.title
        }
    }

    package var toggleTitle: String {
        active ? L10n.text("停止监听", "Stop Listening") : L10n.text("开始监听", "Start Listening")
    }

    @ObservationIgnored private var resultTimer: Task<Void, Never>?
    @ObservationIgnored private var questionTimer: Task<Void, Never>?
    @ObservationIgnored private var defaults: UserDefaults?
    @ObservationIgnored package var onToggle: (() -> Void)?
    @ObservationIgnored package var onPrepare: (() -> Void)?
    @ObservationIgnored package var onStop: (() -> Void)?
    @ObservationIgnored package var onCancel: (() -> Void)?
    @ObservationIgnored package var onEnabled: ((Bool) -> Void)?
    @ObservationIgnored package var onVisionChange: (() -> Void)?

    package func load(from defaults: UserDefaults) {
        self.defaults = defaults
        history.loadPreferences(from: defaults)
        learning.loadPreferences(from: defaults)
        enabled = AppPreferences.skydiveEnabled(in: defaults)
        preferredFast = defaults.object(forKey: AppPreferences.skydivePreferredFastKey) as? Bool ?? true
        codexSelection = .init(
            model: defaults.string(forKey: AppPreferences.skydiveCodexModelKey),
            effort: defaults.string(forKey: AppPreferences.skydiveCodexEffortKey)
                .flatMap(SkydiveReasoningEffort.init(rawValue:)) ?? .none,
            fast: defaults.object(forKey: AppPreferences.skydiveCodexFastKey) as? Bool)
        if AppPreferences.skydiveOpenRouterLimit != nil {
            preferredFast = true
            codexSelection = .init()
        }
        usesCodexObserver = defaults.object(forKey: AppPreferences.skydiveCodexObserverKey) as? Bool ?? true
        codexSpeculationEnabled = defaults.object(forKey: AppPreferences.skydiveCodexSpeculationKey) as? Bool ?? true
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

    package func setCodexModel(_ option: IntentModelOption) {
        guard Self.supportsModel(option) else { return }
        let available = SkydiveReasoningEffort.available(for: option)
        guard let effort = available.contains(reasoningEffort) ? reasoningEffort : available.first else { return }
        applyCodex(.init(model: option.id, effort: effort, fast: preferredFast && option.supportsFast == true))
    }

    package func setFast(_ value: Bool) {
        guard !active, value != codexSelection.fast else { return }
        preferredFast = value
        if AppPreferences.skydiveOpenRouterLimit == nil {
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
        if AppPreferences.skydiveOpenRouterLimit == nil {
            defaults?.set(value.model, forKey: AppPreferences.skydiveCodexModelKey)
            defaults?.set(value.fast, forKey: AppPreferences.skydiveCodexFastKey)
            defaults?.set(value.effort.rawValue, forKey: AppPreferences.skydiveCodexEffortKey)
        }
        codexReady = nil
        codexIssue = nil
        if enabled { onPrepare?() }
    }

    package func setCodexObserverEnabled(_ value: Bool) {
        guard value != usesCodexObserver else { return }
        if active { onStop?() }
        usesCodexObserver = value
        defaults?.set(value, forKey: AppPreferences.skydiveCodexObserverKey)
    }

    package func setLearningEnabled(_ value: Bool) {
        guard value != learning.enabled else { return }
        // Retire the observer, planner thread and any in-flight guide requests
        // before changing which knowledge the next listening session receives.
        if active { onStop?() }
        learning.setEnabled(value)
    }

    package func setCodexSpeculationEnabled(_ value: Bool) {
        guard value != codexSpeculationEnabled, !value || usesCodexObserver else { return }
        if active { onStop?() }
        codexSpeculationEnabled = value
        defaults?.set(value, forKey: AppPreferences.skydiveCodexSpeculationKey)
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

    package func startRequest(_ id: UUID, catalog: Data, memory: Data? = nil, directVisionEnabled: Bool = false)
        -> SkydiveRequest
    {
        .start(
            id, catalog: catalog, screenshots: screenshotsEnabled, codexVision: usesCodexVision,
            codexObserver: usesCodexObserver, effort: reasoningEffort, model: codexSelection.model,
            fast: codexSelection.fast, speculation: usesCodexSpeculation ? true : nil,
            memory: learning.enabled ? memory : nil,
            directVision: directVisionEnabled && usesCodexVision && usesLiveWindow ? true : nil)
    }

    package func interrupt(_ reason: Interruption) {
        guard active else { return }
        chat.cancel(preservingDraft: reason == .superseded, notice: reason.message)
    }

    package func resetStatus() {
        taskText = nil
        toolResult = nil
        commandSpeech = nil
        previousSpeech = chat.entries.last(where: { $0.kind == .user && $0.state != .running })?.id
        question = nil
        detail = nil
        codexModel = nil
        streamedReply = nil
        thinkingSummary = nil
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
        toolResult = nil
        thinkingSummary = nil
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
        toolResult = nil
        phase = .codex
        codexModel = model
        streamedReply = nil
        thinkingSummary = nil
        operation = model
        activeCall = nil
    }

    package func showNativeTool(_ name: String?, receipt: SkydiveLiveChat.Entry? = nil) {
        guard phase == .codex, let codexModel else { return }
        if name != nil {
            streamedReply = nil
            thinkingSummary = nil
        }
        operation = name ?? codexModel
        showReceipt(name == nil ? receipt : nil)
    }

    /// Show the current public summary on the island and in Live Chat only
    /// while inference is active. Keep it out of conversation history.
    package func thinking(_ text: String) {
        guard phase == .codex, let codexModel, operation == codexModel, streamedReply == nil else { return }
        let summary = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty { toolResult = nil }
        thinkingSummary = summary.isEmpty ? nil : summary
    }

    /// Only Codex's decoded user-facing message is eligible for the island.
    package func responding(_ text: String) {
        guard active, phase != .listening, phase != .preparing else { return }
        chat.responding(text)
        if codexModel != nil {
            if !text.isEmpty {
                thinkingSummary = nil
                toolResult = nil
            }
            streamedReply = text.isEmpty ? nil : text
        }
    }

    package func showAction(_ action: SkydiveAction, call: UUID) {
        guard active, phase != .listening else { return }
        toolResult = nil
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

    /// Surface the same outcome as Live Chat without tool arguments or raw output.
    private func showReceipt(_ receipt: SkydiveLiveChat.Entry?) {
        guard let receipt, let status = receipt.status, receipt.kind == .step else {
            toolResult = nil
            return
        }
        toolResult = "\(receipt.text) · \(status)"
        toolTimer = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1250)) } catch { return }
            self?.toolResult = nil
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
