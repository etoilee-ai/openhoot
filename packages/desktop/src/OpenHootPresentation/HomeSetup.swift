import Foundation
import OpenHootContracts
import OpenHootInterface

/// Home keeps the subscription step visible after first-launch setup is deferred.
package struct HomeSetup: Equatable {
    /// The node beside an item.
    package enum Mark: Equatable {
        case done, todo
        /// Under way; the ring fills with the fraction done (0–1), when known.
        case busy(Double?)
        case problem
    }

    package enum Action: Equatable {
        case startModel
        case modelSettings
        case allowPermissions
        case reopen
        case connect
        case signIn(ExecutorsSnapshot.ID)
    }

    package struct Item: Equatable {
        package let title: String
        package let status: String
        package let mark: Mark
        /// The button beside the item, and what it says.
        package let action: Action?
        package let actionTitle: String?

        package var done: Bool { mark == .done }
    }

    package enum Model: Equatable {
        case ready, missing, downloaded, failed, unavailable, verificationPending, settingsUnavailable
        case waitingForInstaller
        case downloading(Int?)
    }

    package let model: Item
    package let permissions: Item
    package let subscription: Item
    private let taskModelReady: Bool
    private let checkingSpeech: Bool
    private let dictationPermissionsGranted: Bool

    package init(
        model: Model, taskModelReady: Bool, missing: [String],
        screenRecordingMissing: Bool = false, reopen: Bool = false,
        snapshot: ExecutorsSnapshot?, intent: ExecutorsSnapshot.ID?
    ) {
        self.model = Self.speech(model, taskModelReady: taskModelReady)
        self.taskModelReady = taskModelReady
        // A nil percentage is the verification phase, including a fresh check of installed files.
        checkingSpeech = model == .verificationPending || model == .downloading(nil)
        dictationReady = model == .ready
        dictationPermissionsGranted = missing.isEmpty
        permissions = Self.permissions(missing: missing, screenRecordingMissing: screenRecordingMissing, reopen: reopen)
        subscription = Self.agent(snapshot, intent: intent)
    }

    package var items: [Item] { [model, permissions, subscription] }
    /// A deferred subscription keeps its connection action without delaying dictation.
    package var requiredRemaining: Int { [model, permissions].filter { !$0.done }.count }
    package var complete: Bool { requiredRemaining == 0 && subscription.done }
    package var onlyChecking: Bool {
        guard permissions.done, taskModelReady, subscription.action == nil else { return false }
        return checkingSpeech || (model.done && !subscription.done)
    }
    package var inputUnset: Bool { !dictationReady || !dictationPermissionsGranted }
    package var taskUnset: Bool {
        !taskModelReady || !permissions.done || subscription.action != nil
    }
    private let dictationReady: Bool

    /// Ask for the permissions shared by both shortcuts before screen recording.
    private static func permissions(missing: [String], screenRecordingMissing: Bool, reopen: Bool) -> Item {
        let title = L10n.text("权限", "Permissions")
        if !missing.isEmpty {
            var outstanding = missing
            if screenRecordingMissing && !reopen {
                outstanding.append(L10n.text("屏幕与系统录音", "Screen & System Audio Recording"))
            }
            return Item(
                title: title,
                status: L10n.text("还差", "Still off: ") + outstanding.joined(separator: L10n.text("、", ", ")),
                mark: .todo, action: .allowPermissions, actionTitle: L10n.text("打开", "Turn on"))
        }
        if reopen {
            return Item(
                title: title,
                status: L10n.text(
                    "屏幕与系统录音已打开，重新打开 OpenHoot 后生效",
                    "Reopen OpenHoot to use Screen & System Audio Recording."),
                mark: .todo, action: .reopen, actionTitle: L10n.text("重新打开", "Reopen"))
        }
        if screenRecordingMissing {
            return Item(
                title: title,
                status: L10n.text("允许语音助手截取当前窗口", "Allow Voice Assistant to capture the current window"),
                mark: .todo, action: .allowPermissions, actionTitle: L10n.text("打开系统设置", "Open Settings"))
        }
        return Item(title: title, status: L10n.text("已授权", "Granted"), mark: .done, action: nil, actionTitle: nil)
    }

    private static func speech(_ model: Model, taskModelReady: Bool) -> Item {
        let title = L10n.text("语音模型", "Speech model")
        let settings = L10n.text("查看设置", "View settings")
        switch model {
        case .ready where taskModelReady:
            return Item(title: title, status: L10n.text("已就绪", "Ready"), mark: .done, action: nil, actionTitle: nil)
        case .ready:
            return Item(
                title: title, status: L10n.text("语音助手的语音模型不可用", "Speech model unavailable for Voice Assistant"),
                mark: .todo, action: .modelSettings, actionTitle: settings)
        case .verificationPending:
            return Item(
                title: title, status: L10n.text("待校验", "Verification pending"),
                mark: .todo, action: nil, actionTitle: nil)
        case .waitingForInstaller:
            return Item(
                title: title, status: L10n.text("等待当前模型操作完成", "Waiting for the current model operation to finish"),
                mark: .busy(nil), action: nil, actionTitle: nil)
        case .downloading(let percent):
            return Item(
                title: title,
                status: percent.map { L10n.text("正在下载 \($0)%", "Downloading \($0)%") }
                    ?? L10n.text("正在校验", "Verifying"),
                mark: .busy(percent.map { Double($0) / 100 }), action: nil, actionTitle: nil)
        case .failed:
            return Item(
                title: title, status: L10n.text("安装未完成", "Installation incomplete"),
                mark: .problem, action: .startModel, actionTitle: L10n.text("重试", "Retry"))
        case .missing:
            return Item(
                title: title, status: L10n.text("还没下载", "Not downloaded"),
                mark: .todo, action: .startModel, actionTitle: L10n.text("下载", "Download"))
        case .downloaded:
            return Item(
                title: title, status: L10n.text("已下载，还没用上", "Downloaded, not in use yet"),
                mark: .todo, action: .startModel, actionTitle: L10n.text("使用", "Use"))
        case .settingsUnavailable:
            return Item(
                title: title, status: L10n.text("无法读取语音输入设置", "Can't read dictation settings"),
                mark: .problem, action: .modelSettings, actionTitle: settings)
        case .unavailable:
            return Item(
                title: title, status: L10n.text("所选语音模型不可用", "Speech model unavailable"),
                mark: .problem, action: .modelSettings, actionTitle: settings)
        }
    }

    /// Use the same readiness rule as task capture, including a saved agent before its first check.
    private static func agent(_ snapshot: ExecutorsSnapshot?, intent: ExecutorsSnapshot.ID?) -> Item {
        let title = L10n.text("AI 订阅", "AI subscription")
        let checking = Item(
            title: title, status: L10n.text("正在检查", "Checking"),
            mark: .busy(nil), action: nil, actionTitle: nil)
        guard let snapshot else { return checking }
        if AgentSetup.ready(snapshot, intent: intent) {
            let name = snapshot.preferred == .claude ? "Claude" : "ChatGPT"
            return Item(
                title: title, status: L10n.text("\(name) · 已连接", "\(name) · Connected"),
                mark: .done, action: nil, actionTitle: nil)
        }
        let needed = snapshot.executors.filter { $0.id == intent || $0.id == snapshot.preferred }
        if let agent = needed.first(where: { $0.state == .signingIn }) {
            let name = AgentSetup.name(agent.id)
            return Item(
                title: title,
                status: L10n.text("在浏览器里登录 \(name)", "Sign in to \(name) in your browser"),
                mark: .busy(nil), action: .signIn(agent.id), actionTitle: L10n.text("登录", "Sign in"))
        }
        // One agent may already be connected while a different role still needs attention.
        let hasSubscription = snapshot.executors.contains(where: AgentSetup.isConnected)
        let proofreading = L10n.text(
            "没有 AI 订阅，就无法使用专有名词校对",
            "Without an AI subscription, proper nouns won’t be checked.")
        if let agent = needed.first(where: { $0.state == .signedOut }) {
            let name = AgentSetup.name(agent.id)
            return Item(
                title: title,
                status: hasSubscription ? L10n.text("\(name) 需要登录", "Sign in to \(name)") : proofreading,
                mark: .todo, action: .signIn(agent.id), actionTitle: L10n.text("登录", "Sign in"))
        }
        if needed.contains(where: { $0.state == .checking }) { return checking }
        if needed.contains(where: { $0.state == .failed || $0.state == .offline }) {
            return Item(
                title: title, status: L10n.text("连接失败", "Connection failed"),
                mark: .problem, action: .connect, actionTitle: L10n.text("重试", "Retry"))
        }
        return Item(
            title: title,
            status: hasSubscription ? L10n.text("请连接所选的 AI 订阅", "Connect the selected subscription") : proofreading,
            mark: .todo, action: .connect, actionTitle: L10n.text("连接", "Connect"))
    }
}
