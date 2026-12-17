import CoreFoundation
import Foundation
import OpenHootContracts

/// Match each native request to a single desktop receipt. The desktop owns MCP and target validity.
struct SkydiveNativeTools {
    struct Outcome: Codable, Equatable {
        enum State: String, Codable { case completed, inProgress, blocked, waitingForSpeech, unrelated }
        enum Barrier: String, Codable { case clear, access, missingInput, uncertainEffect, exhausted }
        let state: State
        var barrier: Barrier?
        var remaining: String?
        let message: String

        private var gap: String { remaining?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

        var shouldContinue: Bool {
            guard barrier == nil || barrier == .clear || barrier == .exhausted else { return false }
            return state == .inProgress || state == .blocked || (state == .completed && !gap.isEmpty)
        }

        static let schema = """
            {"type":"object","properties":{
              "state":{"type":"string","enum":["completed","inProgress","blocked","waitingForSpeech","unrelated"],"description":"Use completed only when evidence verifies the whole goal. Keep acting directly. If yielding with new evidence and work remaining, use inProgress. A gap in quality, an unverified effect or a failed approach is not a blocker. Use blocked only for a specific obstacle that rules out further permitted progress, waitingForSpeech only for missing literal dictation and unrelated for background speech."},
              "barrier":{"type":"string","enum":["clear","access","missingInput","uncertainEffect","exhausted"],"description":"Use clear for remaining work or unverified reversible changes. If the current approach is exhausted, describe the evidence and what changed. Reserve access for denied authorization, missingInput for indispensable missing user information, and uncertainEffect for an unresolved risk of duplicating an irreversible action. An unconfirmed control state can be investigated."},
              "remaining":{"type":"string","description":"Compare the actual result with the latest request, including corrections. Briefly name any unmet or unverified requirement in the user's language. Use an empty string when nothing remains or no task was requested."},
              "message":{"type":"string","description":"Use the user's language. For completed, briefly report the verified result and requested facts. For inProgress, report what changed. For blocked, identify the external constraint and why alternatives cannot work. Otherwise leave empty. No questions or requests for help."}
            },"required":["state","barrier","remaining","message"],"additionalProperties":false}
            """

        func response() throws -> SkydivePlanResult {
            switch state {
            case .waitingForSpeech: return .answer("WAIT_FOR_SPEECH")
            case .unrelated: return .answer("—")
            case .completed, .inProgress, .blocked:
                // Never publish a completion while the model itself identifies unfinished work.
                let text =
                    shouldContinue && !gap.isEmpty ? gap : message.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty, !text.hasPrefix("ACTION "), !text.hasPrefix("TOOL "),
                    !["WAIT_FOR_SPEECH", "NEED_HELP", "—"].contains(text)
                else { throw SkydiveCodexIssue.isolation }
                // A route can be exhausted while the task still has new evidence.
                // The session checks for actual progress before allowing a new stage.
                if shouldContinue { return .inProgress(text) }
                guard state == .completed, barrier == nil || barrier == .clear else {
                    throw SkydivePlannerBlocked(text)
                }
                return .answer(text)
            }
        }
    }

    let definitions: [[String: Any]]
    private let names: Set<String>
    private var seen = Set<String>()
    private(set) var waiting: Call?
    private var queued = [Call]()

    struct Call {
        let requestID: Any
        let name: String
        let token: String
        let arguments: Data
    }

    init(_ catalog: Data) throws {
        definitions = try SkydiveCodexPolicy.nativeTools(definitions: catalog)
        names = Set(definitions.compactMap { $0["name"] as? String })
    }

    func registered(_ item: [String: Any]) -> Bool {
        guard let name = item["tool"] as? String, names.contains(name) else { return false }
        return item["namespace"] == nil || item["namespace"] is NSNull
    }

    mutating func receive(_ frame: [String: Any], thread: String, turn: String) throws {
        guard let request = frame["id"],
            request is String || (request is Int && CFGetTypeID(request as CFTypeRef) != CFBooleanGetTypeID()),
            let params = frame["params"] as? [String: Any], registered(params),
            params["threadId"] as? String == thread, params["turnId"] as? String == turn,
            let key = params["callId"] as? String, !key.isEmpty, key.utf8.count <= 512,
            let name = params["tool"] as? String, let args = params["arguments"] as? [String: Any],
            (waiting?.requestID as? NSObject) != (request as? NSObject),
            !queued.contains(where: { ($0.requestID as? NSObject) == (request as? NSObject) }),
            seen.insert(key).inserted
        else { throw SkydiveCodexIssue.isolation }
        let token = "native-" + UUID().uuidString
        let data = try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys, .withoutEscapingSlashes])
        let call = Call(requestID: request, name: name, token: token, arguments: data)
        if waiting == nil { waiting = call } else { queued.append(call) }
    }

    /// Tool receipts and read-only observations share the same cropped preview boundary.
    static func workspaceURL(_ png: Data) throws -> String {
        guard png.count <= SkydiveRequest.maximumWorkspaceBytes,
            png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        else { throw SkydiveCodexIssue.isolation }
        return "data:image/png;base64," + png.base64EncodedString()
    }

    mutating func resume(token: String, name: String, value: String, failed: Bool, workspace: Data?) throws -> [String:
        Any]
    {
        guard let call = waiting, call.token == token, call.name == name, value.utf8.count <= 64 * 1024
        else { throw SkydiveCodexIssue.isolation }
        var content = [["type": "inputText", "text": value]]
        if let workspace {
            guard call.name == "desktop_screenshot" || SkydiveActionPreview.tools.contains(call.name),
                !failed
            else { throw SkydiveCodexIssue.isolation }
            content.append(["type": "inputImage", "imageUrl": try Self.workspaceURL(workspace)])
        }
        waiting = queued.isEmpty ? nil : queued.removeFirst()
        let result: [String: Any] = ["success": !failed, "contentItems": content]
        return ["id": call.requestID, "result": result]
    }
}
