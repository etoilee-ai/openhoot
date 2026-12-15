import Foundation

/// A problem the core reports, as a stable code with string parameters (docs/contracts/app-helper.md,
/// "提示与采集恢复"). Clients render it in their own language; `legacyText` is the core's own Chinese
/// sentence, which stays in the old text fields byte for byte so Apps without codes keep working.
package struct CoreProblem: Codable, Hashable, Sendable {
    package let code: String
    package let params: [String: String]
    /// True only for a notice carried over from the previous capture.
    package var previous: Bool?
    /// Never encoded: a decoded problem has an empty one, so decoded problems compare by code,
    /// parameters and `previous` alone.
    package var legacyText: String

    package init(_ code: String, _ params: [String: String] = [:], text: String) {
        self.code = code
        self.params = params
        self.previous = nil
        self.legacyText = text
    }

    private enum CodingKeys: String, CodingKey { case code, params, previous }

    package init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        code = try box.decode(String.self, forKey: .code)
        params = try box.decodeIfPresent([String: String].self, forKey: .params) ?? [:]
        previous = try box.decodeIfPresent(Bool.self, forKey: .previous)
        legacyText = ""
    }

    package func encode(to encoder: Encoder) throws {
        var box = encoder.container(keyedBy: CodingKeys.self)
        try box.encode(code, forKey: .code)
        if !params.isEmpty { try box.encode(params, forKey: .params) }
        try box.encodeIfPresent(previous, forKey: .previous)
    }

    /// The problem an error carries, if it was raised with one.
    package static func of(_ error: Error) -> CoreProblem? {
        (error as? any CoreProblemCarrying)?.problem
    }

    /// Parameters that put another sentence inside this one, filling `{name}`: a coded one as
    /// `name.code` plus its own parameters as `name.<param>`; anything else, such as a tool's own
    /// output, as written under `name`.
    package static func embedding(_ name: String, _ problem: CoreProblem?, text: String)
        -> [String: String]
    {
        guard let problem else { return [name: text] }
        var params = ["\(name).code": problem.code]
        for (key, value) in problem.params { params["\(name).\(key)"] = value }
        return params
    }

    /// This code and every code it embeds (`<name>.code` parameters, at any depth).
    package var codesWithin: [String] {
        [code] + params.filter { $0.key.hasSuffix(".code") }.map(\.value).sorted()
    }

    /// The previous capture's notice: same code, `previous: true`, the old prefixed sentence.
    package var carriedOver: CoreProblem {
        var value = self
        value.previous = true
        value.legacyText = "上一段采集：\(legacyText)"
        return value
    }

    /// Every code the core emits (§2.3 of the P5 contract). Clients have Chinese and English copy
    /// for each; an unknown code renders as a generic sentence that names it.
    package static let codes: Set<String> = [
        "page.unavailable",
        "cloud.reconnecting", "capture.detector_unavailable",
        "detect.final_timeout", "detect.final_incomplete", "detect.updates_skipped", "detect.failed",
        "storage.task_history_unreadable", "storage.task_unsaved", "storage.archive_unsaved",
        "storage.pages_unreadable", "storage.context_unsaved",
        "storage.task_context_unsaved", "storage.result_decision_unsaved", "storage.delete_failed",
        "storage.page_unsaved", "storage.feedback_unsaved",
        "speech.local_failed", "speech.audio_lost", "speech.retrying", "speech.reconnecting",
        "speech.network_unavailable",
        "speech.connection_lost_final", "speech.service_unavailable_final",
        "speech.send_failed_final", "speech.final_timeout", "speech.rejected",
        "speech.retry_exhausted", "speech.cloud_paused", "speech.backfill_expired",
        "speech.backfill_interrupted", "speech.backfill_failed", "speech.audio_discarded", "speech.audio_unreadable",
        "speech.recovery_missing",
        "speech.recovery_failed", "speech.recovery_timeout",
        "trace.capacity_reached", "trace.capacity_unknown", "trace.write_failed",
        "cloud.connecting", "cloud.invalid_config", "cloud.budget_reached", "cloud.signed_out",
        "cloud.request_failed",
        "model.intent_settings", "model.local_failed", "model.invalid_response", "model.request_failed",
        "model.invalid_result_decision",
        "model.output_limit", "model.refused", "model.multiple_answers", "model.missing_answer",
        "model.incomplete_response", "model.provider_error", "model.invalid_json",
        "polish.invalid_response",
        "task.action_outcome", "task.interrupted", "task.recovered_not_dispatched", "task.proposal_lapsed",
        "task.proposal_dismissed", "task.blocked_missing_info", "task.handling_request",
        "task.no_result", "task.starting", "task.follow_up_received", "task.persist_failed", "task.result_unsaved",
        "task.context_missing", "task.context_unsaved", "task.invalid_report",
        "task.cleanup_failed", "task.cleanup_interrupted", "task.external_may_be_active", "task.keep_waiting",
        "task.keep_waiting_turns", "task.session_unavailable", "task.session_running",
        "result.routing_interrupted", "result.routing_failed", "result.decision_unsaved",
        "executor.start_failed", "executor.start_timed_out", "executor.claude_no_result",
        "executor.codex_incomplete", "executor.codex_not_done", "executor.session_unavailable",
        "executor.session_restarted", "executor.switching", "executor.agent_problem",
        "executor.saved_missing", "executor.command_missing", "executor.node_missing",
        "executor.node_not_found", "executor.signed_out", "executor.timed_out",
        "executor.settings_unreadable", "executor.settings_version", "executor.settings_invalid",
        "executor.settings_unwritable", "executor.invalid_model", "executor.invalid_effort", "executor.cannot_run",
        "executor.version_silent",
        "executor.version_failed", "executor.found_unusable", "executor.not_executable",
        "executor.offline_unreachable", "executor.offline_refused", "executor.trial_failed",
        "executor.trial_unfinished", "executor.install_unprepared",
        "executor.installer_download_failed", "executor.installer_unreachable",
        "executor.install_unfinished", "executor.install_missing", "executor.install_failed",
        "executor.login_check_timed_out", "executor.login_check_failed", "executor.login_timed_out",
        "executor.login_unfinished", "executor.downloading_installer", "executor.running_installer",
        "executor.downloading", "executor.preparing", "executor.installing", "executor.configuring",
        "executor.installed", "executor.proxy_environment", "executor.proxy_shell",
        "executor.proxy_system", "task.cleanup_done",
        "remote.unreachable", "remote.busy", "remote.no_agent", "remote.runner_disabled",
        "remote.interrupted", "remote.dismissed", "remote.result_invalid", "remote.no_machine",
        "page.not_selected", "page.interrupted", "page.history_unreadable", "page.no_text",
        "page.state_unsaved", "page.incomplete", "page.cancelled", "page.buffer_too_large",
        "page.http_failed", "page.no_stream", "page.stream_closed", "page.signed_out",
        "page.budget_reached", "page.rate_limited", "page.model_unavailable", "page.total_timeout",
        "page.first_output_timeout", "page.stream_stalled", "page.invalid_stream", "page.api_error",
        "page.too_large", "page.no_html", "page.refused", "page.unfinished", "page.api_key_missing",
        "page.text_missing", "page.in_progress",
    ]
}

/// An error raised with a problem code. `localizedDescription` stays the legacy sentence.
package protocol CoreProblemCarrying: Error {
    var problem: CoreProblem? { get }
}

extension GenerativeUIError: CoreProblemCarrying {
    package var problem: CoreProblem? {
        switch self {
        case .emptyAPIKey: CoreProblem("page.api_key_missing", text: errorDescription ?? "")
        case .emptyResultText: CoreProblem("page.text_missing", text: errorDescription ?? "")
        case .operationInProgress: CoreProblem("page.in_progress", text: errorDescription ?? "")
        case .message: nil
        case .problem(let value): value
        }
    }
}
