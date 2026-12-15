import Foundation
import OpenHootPorts

import struct OpenHootContracts.CoreProblem
import protocol OpenHootContracts.CoreProblemCarrying

/// What each agent CLI needs: its command, how it reports its version and login, and how to sign in.
extension ExecutorID {
    package var command: String { rawValue }
    package var loginStatusArguments: [String] {
        self == .codex ? ["login", "status"] : ["auth", "status"]
    }
    package var loginArguments: [String] { self == .codex ? ["login"] : ["auth", "login"] }
    package var loginCommandHint: String { self == .codex ? "codex login" : "claude auth login" }
    /// Claude Code's printed fallback page shows a code to paste back; Codex's returns to localhost.
    package var loginAcceptsCode: Bool { self == .claude }

    /// Setup and task preflight must agree, even if a timed-out CLI printed a partial status.
    func loginProblem(_ outcome: BoundedCommand.Outcome) -> ExecutorProblem? {
        if outcome.timedOut {
            return ExecutorProblem(
                .timedOut, self, CoreProblem("executor.login_check_timed_out", text: "检查登录状态超时，请重试。"))
        }
        guard let signedIn = signedIn(statusOutput: outcome.output, exitCode: outcome.status) else {
            return ExecutorProblem(
                .failed, self, CoreProblem("executor.login_check_failed", text: "无法确认登录状态，请重试。"))
        }
        return signedIn ? nil : .signedOut(self)
    }

    /// Whether `status` output says the CLI is signed in; nil when it says neither.
    package func signedIn(statusOutput output: String, exitCode: Int32) -> Bool? {
        switch self {
        case .codex:
            let lower = output.lowercased()
            if lower.contains("not logged in") { return false }
            return exitCode == 0 && lower.contains("logged in") ? true : nil
        case .claude:
            guard let start = output.firstIndex(of: "{"), let end = output.lastIndex(of: "}"),
                let object = try? JSONSerialization.jsonObject(
                    with: Data(output[start...end].utf8)) as? [String: Any],
                let loggedIn = object["loggedIn"] as? Bool, !loggedIn || exitCode == 0
            else { return nil }
            return loggedIn
        }
    }

    /// Whether an agent's error text reports a missing or rejected login.
    package func reportsSignedOut(_ text: String) -> Bool {
        let lower = text.lowercased()
        return [
            "not logged in", "please run /login", "run `codex login`", "codex login",
            "invalid api key", "authentication_error", "unauthorized", "oauth token",
            "login required",
        ].contains { lower.contains($0) }
    }

    /// Whether an agent's error text says it could not reach its service.
    package func reportsOffline(_ text: String) -> Bool {
        let lower = text.lowercased()
        return [
            "stream disconnected", "error sending request", "connection error",
            "connection refused", "connection reset", "could not resolve host", "getaddrinfo",
            "enotfound", "econnrefused", "econnreset", "network is unreachable", "unable to connect",
            "failed to connect", "fetch failed", "internet connection appears to be offline",
        ].contains { lower.contains($0) }
    }
}

/// Why an executor cannot run a task, worded for the person and naming the next step.
package struct ExecutorProblem: Error, LocalizedError, Equatable, CoreProblemCarrying {
    package enum Kind: String, Sendable {
        case notFound, runtimeMissing, signedOut, timedOut, settingsUnreadable, failed
    }
    package let kind: Kind
    package let executor: ExecutorID
    /// The explanation without the executor's name, for "<name> 无法启动（reason）", with its code.
    package let explanation: CoreProblem

    package init(_ kind: Kind, _ executor: ExecutorID, _ explanation: CoreProblem) {
        self.kind = kind
        self.executor = executor
        self.explanation = explanation
    }

    package var reason: String { explanation.legacyText }

    package var errorDescription: String? { "\(executor.displayName)：\(reason)" }

    /// The explanation with the executor's name, as `errorDescription` words it.
    package var problem: CoreProblem? {
        CoreProblem(
            "executor.agent_problem",
            ["agent": executor.displayName].merging(
                CoreProblem.embedding("reason", explanation, text: reason)
            ) { $1 },
            text: errorDescription ?? "")
    }

    package static func missingSaved(_ executor: ExecutorID, path: String) -> ExecutorProblem {
        .init(
            .notFound, executor,
            CoreProblem(
                "executor.saved_missing", ["path": path],
                text: "保存的位置 \(path) 已不存在，请在「设置 › AI 订阅」重新连接"))
    }
    package static func missingCommand(_ executor: ExecutorID) -> ExecutorProblem {
        .init(
            .notFound, executor,
            CoreProblem(
                "executor.command_missing", ["command": executor.command],
                text: "找不到 \(executor.command) 命令，请在「设置 › AI 订阅」连接"))
    }
    package static func missingNode(_ executor: ExecutorID, node: String) -> ExecutorProblem {
        .init(
            .runtimeMissing, executor,
            CoreProblem(
                "executor.node_missing", ["node": node],
                text: "它需要的 Node（\(node)）已不存在，请在「设置 › AI 订阅」重新连接"))
    }
    package static func noNode(_ executor: ExecutorID, script: String) -> ExecutorProblem {
        .init(
            .runtimeMissing, executor,
            CoreProblem(
                "executor.node_not_found", ["path": script], text: "\(script) 是 Node 脚本，但没有找到 Node")
        )
    }
    package static func signedOut(_ executor: ExecutorID) -> ExecutorProblem {
        .init(
            .signedOut, executor,
            CoreProblem(
                "executor.signed_out", ["command": executor.loginCommandHint],
                text: "未登录，请在「设置 › AI 订阅」登录，或在终端运行 \(executor.loginCommandHint)"))
    }
    package static func timedOut(_ executor: ExecutorID, seconds: Double) -> ExecutorProblem {
        let seconds = "\(Int(seconds.rounded()))"
        return .init(
            .timedOut, executor,
            CoreProblem("executor.timed_out", ["seconds": seconds], text: "\(seconds) 秒内没有完成，已停止"))
    }
    /// `error` is why `executors.json` could not be read, with its code when it has one.
    package static func unreadableSettings(_ executor: ExecutorID, _ error: Error)
        -> ExecutorProblem
    {
        let detail = ExecutorText(error)
        return .init(
            .settingsUnreadable, executor,
            CoreProblem(
                "executor.settings_unreadable", detail.embedded(as: "detail"),
                text: "执行器设置无法读取（\(detail.text)），请在「设置 › AI 订阅」重新连接"))
    }
}
