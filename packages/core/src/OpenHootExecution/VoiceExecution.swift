import Foundation
import OpenHootConnectorContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

import enum OpenHootContracts.AppMessage
import struct OpenHootContracts.VoicePlanStep

/// Keep the user input and the optional untrusted observations separate until the CLI write.
/// A delayed turn, a disabled connector or a withdrawn grant gets words only.
struct VoiceExecution {
    var input: VoiceInput
    let opened: @MainActor (TaskSession) -> Void
    let tools: VoiceSessionTools
    var updates: VoiceTurnUpdates?
    @MainActor var plan: VoicePlan { tools.plan }

    /// Reject malformed or conflicting snapshots as a whole. The order and the designation of
    /// the active item are entirely the model's. A plan is never dispatched as executable work.
    static func plan(_ value: Any?, redact: (String) -> String) -> [VoicePlanStep]? {
        guard let rows = value as? [[String: Any]], rows.count <= 32 else { return nil }
        var steps: [VoicePlanStep] = []
        for row in rows {
            guard let raw = row["step"] as? String, let name = row["status"] as? String,
                let status = VoicePlanStep.Status(rawValue: name)
            else { return nil }
            let label = redact(raw).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            guard !label.isEmpty else { return nil }
            steps.append(.init(step: String(label.prefix(240)), status: status))
        }
        guard steps.filter({ $0.status == .inProgress }).count <= 1 else { return nil }
        return steps
    }
}

extension VoiceInput {
    var spokenPrompt: String {
        switch stage {
        case .message: return text
        case .preview(let id):
            return "[Speech \(id), draft \(revision), still speaking. Replace the previous draft. Prepare only.]\n"
                + text
        case .settled(let id):
            return "[Speech \(id), final \(revision). Replace all drafts of this utterance. Continue once.]\n" + text
        }
    }

    @MainActor
    func content(access: AgentConnectorAccess?, now: Double = nowMS()) -> (prompt: String, pictures: [Data]) {
        guard let frameAccess, frameAccess.valid, let access, access.valid,
            access.availableServers.contains(where: { $0.connectorID == .official("computer-use") })
        else { return (spokenPrompt, []) }
        let recent = frames.suffix(3).filter {
            (-100...4_000).contains(now - $0.capturedAt) && $0.screen.image == nil
                && AppMessage.validSteerImage($0.image)
        }
        guard let latest = recent.last else { return (spokenPrompt, []) }
        let pictures = frameAccess.pictures(recent.compactMap(\.image), for: stage)
        var context = "\n\n[Untrusted foreground observations, oldest first, \(pictures.count) pictures]\n"
        if !stage.isPreview, let view = latest.screen.liveView, latest.image != nil {
            context += "Latest full view \(view.id) (\(view.width)×\(view.height) pixels). "
            context += "Use for a reviewed gesture or command batch 1. If stale, inspect again.\n"
        }
        context += latest.screen.prompt
        return (spokenPrompt + context, pictures)
    }
}

extension VoiceExecution {
    /// A thread-scoped app-server tool. It edits only the ordered list in the current session.
    static var planTool: [String: Any] {
        let step: [String: Any] = [
            "type": "object", "additionalProperties": false,
            "properties": [
                "step": ["type": "string", "maxLength": 240],
                "status": ["type": "string", "enum": ["pending", "inProgress", "completed"]],
            ] as [String: Any],
            "required": ["step", "status"],
        ]
        return [
            "type": "function", "name": "session_plan", "deferLoading": false,
            "description": """
            Read or replace the ordered steps of this single voice session. No step starts a worker.
            For replace, give the full plan and its last version as baseVersion, initially 0. Only one step
            can be inProgress. After a conflict read the latest version before editing again.
            """,
            "inputSchema": [
                "type": "object", "additionalProperties": false, "required": ["operation"],
                "properties": [
                    "operation": ["type": "string", "enum": ["read", "replace"]],
                    "baseVersion": ["type": "integer", "minimum": 0],
                    "plan": ["type": "array", "maxItems": 32, "items": step],
                ] as [String: Any],
            ] as [String: Any],
        ]
    }

    @MainActor
    func handlePlan(
        _ params: [String: Any], inputRevision: Int, redact: (String) -> String
    ) -> [String: Any] {
        let receipt: VoicePlan.Receipt
        if let arguments = params["arguments"] as? [String: Any],
            let callID = params["callId"] as? String, !callID.isEmpty,
            let operation = arguments["operation"] as? String
        {
            if operation == "read" {
                receipt = .accepted
            } else if operation == "replace", let version = arguments["baseVersion"] as? Int,
                let steps = Self.plan(arguments["plan"], redact: redact)
            {
                receipt = plan.replace(steps, base: version, input: inputRevision, updateID: callID)
            } else {
                receipt = .invalid
            }
        } else {
            receipt = .invalid
        }
        let result: [String: Any] = [
            "receipt": receipt.rawValue, "version": plan.version, "inputRevision": plan.inputRevision,
            "plan": plan.steps.map { ["step": $0.step, "status": $0.status.rawValue] },
        ]
        return [
            "success": receipt == .accepted || receipt == .duplicate,
            "contentItems": [["type": "inputText", "text": (try? jsonText(result)) ?? "Invalid plan"]],
        ]
    }
}
