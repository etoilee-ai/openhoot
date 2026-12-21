import ApplicationServices
import Carbon.HIToolbox
import CoreFoundation
import Foundation
import OpenHootContracts
import OpenHootInterface

@MainActor protocol SkydiveInferenceLane: AnyObject {
    func prepare(model: String) async throws -> UUID
    func send(_ payload: Data, connection: UUID) async throws
    func receive(connection: UUID) async throws -> Data
    func close(connection: UUID?)
}

extension SkydiveResponseLane: SkydiveInferenceLane {}

/// Desktop boundary for one listening session. The helper gets opaque socket
/// identities and response events, never account data, URLs or credentials.
@MainActor
package final class SkydiveInferenceTransport {
    private typealias Object = [String: Any]
    private typealias Job = (lane: SkydiveLane, task: Task<Void, Never>)
    private let selection: SkydiveCodexSelection
    private let makeLane: (SkydiveLane) -> any SkydiveInferenceLane
    private var sockets = [SkydiveLane: any SkydiveInferenceLane]()
    private let run: (String) async throws -> String
    private let availableEfforts: () -> [SkydiveReasoningEffort]
    private var jobs: [UUID: Job] = [:]
    private var closed = false
    private var visual = SkydiveResponsesSocket.Stream()

    package static var usesOpenRouter: Bool {
        #if DEBUG
            SkydiveRouterAccount.shared.configured
        #else
            false
        #endif
    }

    package convenience init(selection: SkydiveCodexSelection, plan: ChatGPTPlan = .shared, useOpenRouter: Bool? = nil)
    {
        #if DEBUG
            if useOpenRouter ?? Self.usesOpenRouter, SkydiveRouterAccount.shared.available {
                self.init(
                    selection: selection, makeLane: { SkydiveRouterLane($0, account: .shared) },
                    run: { try await SkydiveShell().run($0) }, availableEfforts: { [.none] })
                return
            }
        #endif
        self.init(
            selection: selection,
            makeLane: { _ in SkydiveResponseLane(plan: plan) },
            run: { try await SkydiveShell().run($0) },
            availableEfforts: {
                guard let model = plan.modelOptions.first(where: { $0.id == selection.model }) else { return [] }
                return SkydiveReasoningEffort.available(for: model)
            })
    }

    init(
        selection: SkydiveCodexSelection, makeLane: @escaping (SkydiveLane) -> any SkydiveInferenceLane,
        run: @escaping (String) async throws -> String, availableEfforts: @escaping () -> [SkydiveReasoningEffort]
    ) {
        self.selection = selection
        self.makeLane = makeLane
        self.run = run
        self.availableEfforts = availableEfforts
    }

    private var controlEffort: SkydiveReasoningEffort {
        let options = availableEfforts()
        if options.isEmpty || options.contains(.none) { return .none }
        return options.contains(.low) ? .low : selection.effort
    }

    package func close() {
        closed = true
        for job in jobs.values { job.task.cancel() }
        jobs.removeAll()
        for socket in sockets.values { socket.close(connection: nil) }
    }

    package static func motionAccess() -> Bool {
        !IsSecureEventInputEnabled() && AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
    }

    package func handle(
        ticket: UUID, lane: SkydiveLane, command: SkydiveWireCommand, allowImages: Bool, allowActions: Bool,
        allowMotion: @escaping @MainActor () -> Bool = { SkydiveInferenceTransport.motionAccess() },
        reply: @escaping @MainActor (SkydiveWireReply) -> Void
    ) {
        guard !closed, jobs[ticket] == nil else { return reply(.failed(.isolation)) }
        switch command {
        case .cancel(let target):
            if let job = jobs[target], job.lane == lane { job.task.cancel() }
            return reply(.done)
        case .close(let id):
            sockets[lane]?.close(connection: id)
            return reply(.done)
        default: break
        }
        // Only an active command may initiate or consume a reflection.
        // Teardown of an unused lane must not create a socket.
        guard lane != .reflection || allowActions else { return reply(.failed(.isolation)) }
        let task = Task { [weak self] in
            guard let self else { return }
            defer { jobs[ticket] = nil }
            do {
                try Task.checkCancellation()
                let response: SkydiveWireReply
                switch command {
                case .open:
                    let socket = sockets[lane] ?? makeLane(lane)
                    sockets[lane] = socket
                    response = .opened(try await socket.prepare(model: selection.model))
                case .send(let id, let data):
                    guard let socket = sockets[lane] else { throw SkydiveCodexIssue.isolation }
                    let payload = try await checked(
                        data, lane: lane, allowImages: allowImages, allowActions: allowActions, allowMotion: allowMotion
                    )
                    try Task.checkCancellation()
                    try await socket.send(payload, connection: id)
                    response = .done
                case .read(let id):
                    guard let socket = sockets[lane] else { throw SkydiveCodexIssue.isolation }
                    let data = try await nextEvent(socket, id: id, lane: lane)
                    return try chunks(data, reply: reply)
                case .shell(let command):
                    guard lane == .main, allowActions, command.utf8.count <= 64 * 1024 else {
                        throw SkydiveCodexIssue.isolation
                    }
                    let output = try await run(command)
                    return try chunks(Data(output.utf8), reply: reply)
                case .close, .cancel: return
                }
                try Task.checkCancellation()
                reply(response)
            } catch {
                if !Task.isCancelled && !closed { reply(.failed(Self.issue(error))) }
            }
        }
        jobs[ticket] = (lane, task)
    }

    private func chunks(_ data: Data, reply: @MainActor (SkydiveWireReply) -> Void) throws {
        guard data.count <= 8 * 1024 * 1024 else { throw SkydiveCodexIssue.isolation }
        var offset = data.startIndex
        repeat {
            try Task.checkCancellation()
            let end = min(offset + SkydiveRequest.screenshotChunkBytes, data.endIndex)
            reply(.chunk(data.subdata(in: offset..<end), last: end == data.endIndex))
            offset = end
        } while offset < data.endIndex
    }

    /// Filter deltas at the socket. A read RPC can stay open while a steering RPC writes.
    private func nextEvent(_ socket: any SkydiveInferenceLane, id: UUID, lane: SkydiveLane) async throws -> Data {
        struct Tag: Decodable { let type: String }
        let decoder = JSONDecoder()
        while true {
            let data = try await socket.receive(connection: id)
            guard let type = (try? decoder.decode(Tag.self, from: data))?.type, !type.isEmpty else {
                socket.close(connection: id)
                throw SkydiveCodexIssue.isolation
            }
            if lane == .reflection {
                // No streamed content, tool events, reasoning or steering can
                // feed the other two readers. Only expose the final public reply.
                switch type {
                case "response.created", "response.failed", "response.cancelled", "error": return data
                case "response.completed":
                    guard let event = try? JSONSerialization.jsonObject(with: data) as? Object,
                        var response = event["response"] as? Object, let output = response["output"] as? [Object]
                    else { throw SkydiveCodexIssue.isolation }
                    let messages = output.filter { $0["type"] as? String != "reasoning" }
                    guard messages.count == 1, let item = messages.first,
                        item["type"] as? String == "message", item["role"] as? String == "assistant",
                        item["phase"] as? String != "commentary", let parts = item["content"] as? [Object],
                        !parts.isEmpty,
                        parts.allSatisfy({ $0["type"] as? String == "output_text" && $0["text"] is String })
                    else { throw SkydiveCodexIssue.isolation }
                    response["output"] = messages
                    return try JSONSerialization.data(withJSONObject: ["type": type, "response": response] as Object)
                case "response.incomplete": throw SkydiveCodexIssue.isolation
                default: continue
                }
            }
            if lane == .control {
                // Both visual routes validate the assistant item and sequence before
                // a streamed line can move the pointer or press a key.
                if type == "response.created" { visual = SkydiveResponsesSocket.Stream() }
                if type != "error" && type != "response.failed" {
                    do { _ = try visual.read(data) { _ in } } catch {
                        socket.close(connection: id)
                        visual = SkydiveResponsesSocket.Stream()
                        throw SkydiveCodexIssue.isolation
                    }
                }
                if type == "response.completed" { visual = SkydiveResponsesSocket.Stream() }
            }
            switch type {
            case "response.created", "response.completed", "response.failed", "response.incomplete",
                "response.cancelled",
                "error", "response.web_search_call.in_progress", "response.reasoning_summary_text.delta":
                return data
            case "response.output_text.delta" where lane == .control: return data
            case "response.output_item.done" where lane == .main:
                // Only the leading read can overlap the response tail. Never
                // forward a second copy of a batch, shell command or gesture.
                if let event = try? JSONSerialization.jsonObject(with: data) as? Object,
                    event["output_index"] as? Int == 0, let item = event["item"] as? Object,
                    item["type"] as? String == "function_call", let name = item["name"] as? String,
                    SkydiveAction.streamableReads.contains(name)
                {
                    return data
                }
            default:
                if type.hasPrefix("response.steer.") { return data }
            }
        }
    }

    private func checked(
        _ data: Data, lane: SkydiveLane, allowImages: Bool, allowActions: Bool, allowMotion: @MainActor () -> Bool
    ) async throws -> Data {
        guard data.count <= 12 * 1024 * 1024, var body = (try? JSONSerialization.jsonObject(with: data)) as? Object,
            Self.validInput(body["input"], images: lane == .control && allowImages)
        else { throw SkydiveCodexIssue.isolation }
        switch body["type"] as? String {
        case "response.create":
            guard body["model"] as? String == selection.model, Self.isFalse(body["store"]),
                let tools = (body["tools"] ?? []) as? [Object],
                tools.allSatisfy({ Self.allowed($0, lane: lane) })
            else { throw SkydiveCodexIssue.isolation }
            if Self.isFalse(body["generate"]) {
                guard (body["input"] as? [Any])?.isEmpty == true else { throw SkydiveCodexIssue.isolation }
            } else if !allowActions {
                throw SkydiveCodexIssue.isolation
            }
            var adjusted = false
            if lane == .reflection {
                guard allowActions, try Self.validReflection(body) else { throw SkydiveCodexIssue.isolation }
                body["reasoning"] = ["effort": controlEffort.rawValue]
                adjusted = true
            } else if lane == .control, var reasoning = body["reasoning"] as? Object,
                reasoning["effort"] as? String == "none", controlEffort != .none
            {
                reasoning["effort"] = controlEffort.rawValue
                body["reasoning"] = reasoning
                adjusted = true
            }
            if lane == .control, allowImages, let images = SkydiveMotionImages(body["input"]) {
                // An explicit PNG stays available with live context disabled.
                // Motion pairs always need the additional live sharing grant.
                if allowMotion() {
                    body["input"] = try await images.messages()
                    try Task.checkCancellation()
                    // The command or sharing grant can change while ImageIO runs off the main actor.
                    guard allowMotion() else { throw SkydiveCodexIssue.isolation }
                    adjusted = true
                } else if images.isPair {
                    throw SkydiveCodexIssue.isolation
                }
            }
            if adjusted {
                return try JSONSerialization.data(
                    withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
            }
        case "response.steer":
            guard lane == .main, allowActions, Set(body.keys) == ["type", "previous_response_id", "input"],
                let id = body["previous_response_id"] as? String, !id.isEmpty
            else { throw SkydiveCodexIssue.isolation }
        default: throw SkydiveCodexIssue.isolation
        }
        return data
    }

    private static func validReflection(_ body: Object) throws -> Bool {
        // No continuation, warm-up, tool receipts, references or media. Pin
        // the output contract rather than accepting arbitrary schema fields.
        guard
            Set(body.keys).isSubset(of: [
                "type", "model", "store", "instructions", "input", "tools", "reasoning", "service_tier", "text",
            ]), body["instructions"] is String, let input = body["input"] as? [[String: String]],
            input.count == 1, let user = input.first, user.count == 2, user["role"] == "user",
            user["content"]?.isEmpty == false,
            body["service_tier"] == nil
                || ["default", SkydiveResponsesAPI.fastTier].contains(body["service_tier"] as? String ?? ""),
            let text = body["text"] as? Object
        else { return false }
        let expected = ["format": SkydiveResponsesAPI.reflectionFormat]
        return try JSONSerialization.data(withJSONObject: text, options: [.sortedKeys])
            == JSONSerialization.data(withJSONObject: expected, options: [.sortedKeys])
    }

    private static func isFalse(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
        return !number.boolValue
    }

    private static func allowed(_ tool: Object, lane: SkydiveLane) -> Bool {
        switch tool["type"] as? String {
        case "web_search": return lane == .main
        case "namespace":
            guard lane == .main, tool["name"] as? String == "desktop",
                let functions = tool["tools"] as? [Object]
            else { return false }
            return functions.allSatisfy {
                guard $0["type"] as? String == "function", let name = $0["name"] as? String else { return false }
                return name == "shell" || SkydiveCapabilities.owner(of: name) != nil
            }
        default: return false
        }
    }

    /// Workspace images may occur inside both message content and tool outputs.
    private static func validInput(_ value: Any?, images: Bool) -> Bool {
        if let array = value as? [Any] { return array.allSatisfy { validInput($0, images: images) } }
        guard let object = value as? Object else { return value is String }
        guard object["type"] as? String != "tool_search_output" else { return false }
        if object["type"] as? String == "input_image" || object["image_url"] != nil {
            guard images, object["type"] as? String == "input_image", let url = object["image_url"] as? String,
                url.hasPrefix("data:image/png;base64,iVBORw0KGgo"), object["file_id"] == nil
            else { return false }
        }
        guard object["type"] as? String != "input_file" else { return false }
        return object.values.allSatisfy {
            !($0 is [Any] || $0 is Object) || validInput($0, images: images)
        }
    }

    private static func issue(_ error: Error) -> SkydiveCodexIssue {
        if let issue = error as? SkydiveCodexIssue { return issue }
        switch error as? VoiceServiceError {
        case .expired, .signIn, .scope, .identity, .storage: return .signIn
        case .models: return .model
        case .limit: return .usageLimit
        case .format: return .isolation
        case .rejected: return .rejected
        default: return .connection
        }
    }
}
