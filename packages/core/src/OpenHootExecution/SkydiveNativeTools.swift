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
              "state":{"type":"string","enum":["completed","inProgress","blocked","waitingForSpeech","unrelated"],"description":"Complete only verified goals. Keep acting on gaps or failed attempts in this turn. Block only if no permitted route remains."},
              "barrier":{"type":"string","enum":["clear","access","missingInput","uncertainEffect","exhausted"],"description":"Default clear, including reversible uncertainty. access = permission denied, missingInput = essential information absent, uncertainEffect = irreversible replay risk, exhausted = approach spent."},
              "remaining":{"type":"string","description":"Unmet or unverified requirements after corrections, in the user's language. Empty if none."},
              "message":{"type":"string","description":"Brief verified result and requested facts, progress or specific blocker ruling out alternatives. Use the user's language. Otherwise empty."}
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

    // Keep the initial prefix stable across windows and utterances. Search
    // exposes the remaining native functions with their full argument schemas.
    private static let extrasNamespace = "desktop_extras"
    private static let primary: Set<String> = [
        "desktop_snapshot", "desktop_find", "desktop_screenshot", "desktop_click", "desktop_type",
        "desktop_set_value", "desktop_press", "desktop_scroll", "desktop_mouse_click", "desktop_drag",
        "desktop_launch", "desktop_close_app", "desktop_list_windows", "desktop_focus_window", "desktop_batch",
        "desktop_plan", "desktop_mouse_wheel", "desktop_control",
    ]

    let definitions: [[String: Any]]
    let proposalDefinitions: [[String: Any]]
    private let names: Set<String>
    private let deferredNames: Set<String>
    private var seen = Set<String>()
    private(set) var waiting: Call?
    private var queued = [Call]()

    /// A read can arrive while the desktop is still executing its preceding
    /// action. Only the immediate successor can observe the same result.
    func hasQueuedSnapshot(after token: String) -> Bool {
        guard waiting?.token == token, let next = queued.first, !next.superseded, next.name == "desktop_snapshot",
            let options = try? JSONSerialization.jsonObject(with: next.arguments) as? [String: Any]
        else { return false }
        return options.keys.allSatisfy { $0 == "include_bounds" || $0 == "timeout_ms" }
    }

    /// Only coalesce a duplicate already waiting for this same in-flight read.
    /// A new request after a reply, a target change or an intervening action
    /// requires a separate observation and a new set of references.
    func concurrentSnapshot(after token: String) -> String? {
        guard let waiting, waiting.name == "desktop_snapshot", !waiting.superseded,
            let next = queued.first, waiting.arguments == next.arguments,
            hasQueuedSnapshot(after: token)
        else { return nil }
        return next.token
    }

    struct Call {
        let requestID: Any
        let name: String
        let token: String
        let arguments: Data
        var superseded = false
    }

    /// A call already handed to the desktop owns its real receipt. Answer
    /// pending RPCs in order, without dispatching actions for the old goal.
    mutating func supersedePending() {
        waiting?.superseded = true
        for index in queued.indices { queued[index].superseded = true }
    }

    init(_ catalog: Data, deferred: Bool = false) throws {
        let tools = try SkydiveCodexPolicy.nativeTools(definitions: catalog)
        proposalDefinitions = SkydiveMCPCatalog.proposalTools(tools)
        names = Set(tools.compactMap { $0["name"] as? String })
        let extras = names.subtracting(Self.primary)
        // Native search itself adds a schema and a discovery round trip. Keep
        // small catalogs flat when there is little metadata to amortize it over.
        guard deferred, extras.count >= 6 else {
            definitions = tools
            deferredNames = []
            return
        }
        deferredNames = extras
        var direct = [[String: Any]]()
        var hidden = [[String: Any]]()
        for var tool in tools {
            if let name = tool["name"] as? String, extras.contains(name) {
                tool["deferLoading"] = true
                hidden.append(tool)
            } else {
                direct.append(tool)
            }
        }
        // Codex requires a namespace for deferred dynamic functions.
        direct.append([
            "type": "namespace", "name": Self.extrasNamespace, "tools": hidden,
            "description":
                "Other agent-desktop tools including element state, selection, keyboard, pointer, clipboard, apps, windows, displays, waits, notifications, permissions, sessions, traces and sandboxes.",
        ])
        definitions = direct
    }

    func registered(_ item: [String: Any]) -> Bool {
        guard let name = item["tool"] as? String, names.contains(name) else { return false }
        if deferredNames.contains(name) { return item["namespace"] as? String == Self.extrasNamespace }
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

    mutating func resume(
        token: String, name: String, value: String, failed: Bool, workspace: SkydiveHostImage?
    ) throws -> [String: Any] {
        guard let call = waiting, call.token == token, call.name == name, value.utf8.count <= 64 * 1024
        else { throw SkydiveCodexIssue.isolation }
        var content = [["type": "inputText", "text": value]]
        if let workspace {
            switch workspace {
            case .workspace:
                guard !failed,
                    call.name == "desktop_screenshot" || call.name == "desktop_control"
                        || SkydiveAction(target: call.name, arguments: call.arguments).supportsPreview
                else { throw SkydiveCodexIssue.isolation }
            case .refusedKey:
                guard failed, call.name == "desktop_press" else { throw SkydiveCodexIssue.isolation }
            case .displacedClick:
                guard failed, call.name == "desktop_mouse_click" else { throw SkydiveCodexIssue.isolation }
            }
            content.append(["type": "inputImage", "imageUrl": try Self.workspaceURL(workspace.png)])
        }
        waiting = queued.isEmpty ? nil : queued.removeFirst()
        let result: [String: Any] = ["success": !failed, "contentItems": content]
        return ["id": call.requestID, "result": result]
    }
}
