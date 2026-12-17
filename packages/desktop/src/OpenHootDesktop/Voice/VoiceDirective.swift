import Foundation
import ImageIO
import OpenHootConnectorContracts
import OpenHootConnectors

/// Terra can return ordered commands. Directions and compact clicks bind to the
/// current native receipt. Neither can grant approval or execute a partial command.
struct VoiceDirective: Sendable {
    let step: VoiceSteering.Step?
    let names: Set<String>
    let clickSurface: LocalToolPicture?

    let allowsMultiple: Bool
    var voiceControlIDs: Set<String> = []
    var speechPrefix: VoiceSpeechPrefix?

    /// Only an exact reference in this observation can become an Accessibility action.
    func control(_ token: String) throws -> String {
        let digits = token.dropFirst()
        guard token.first == "#", (1...15).contains(digits.utf8.count), digits.first != "0",
            digits.utf8.allSatisfy({ (48...57).contains($0) })
        else { throw VoiceServiceError.invalidCall }
        let element = "e" + String(digits)
        guard voiceControlIDs.contains(element) else { throw VoiceServiceError.invalidCall }
        return element
    }

    /// A compact, fixed shape keeps metadata and a spoken acknowledgment out
    /// of the executable command. Follow-on directions use one character.
    var format: [String: Any] {
        var choices = names
        if step != nil {
            choices = Set(step?.available ?? [])
            choices.formUnion(["?", "DONE", "BLOCKED"])
        }
        let schema: [String: Any] = [
            "type": "object", "additionalProperties": false, "required": ["op", "value"],
            "properties": [
                "op": ["type": "string", "enum": choices.sorted()] as [String: Any],
                "value": ["type": "string"],
            ] as [String: Any],
        ]
        let result: [String: Any]
        if allowsMultiple {
            let list: [String: Any] = ["type": "array", "minItems": 1, "items": schema]
            result = [
                "type": "object", "additionalProperties": false, "required": ["commands"],
                "properties": ["commands": list],
            ]
        } else {
            result = schema
        }
        return ["type": "json_schema", "name": "desktop_input", "strict": true, "schema": result]
    }

    /// Expand the short spelling into the existing gesture contract. The device
    /// still validates its live ticket, pixels and target before posting a click.
    private func click(_ value: String) throws -> String {
        let fields = value.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: false)
        func pixel(_ text: Substring) -> Int? {
            guard (1...4).contains(text.utf8.count), text.allSatisfy({ $0.isASCII && $0.isNumber }),
                let n = Int(text), (0...1599).contains(n)
            else { return nil }
            return n
        }
        guard let picture = clickSurface, let view = picture.view, fields.count == 4,
            let x = pixel(fields[1]), let y = pixel(fields[2]),
            let source = CGImageSourceCreateWithData(picture.data as CFData, nil),
            let metadata = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = metadata[kCGImagePropertyPixelWidth] as? Int, x < width,
            let height = metadata[kCGImagePropertyPixelHeight] as? Int, y < height
        else { throw VoiceServiceError.invalidCall }
        let summary = String(fields[3]).trimmingCharacters(in: .whitespaces)
        guard (1...300).contains(summary.count), summary.contains(where: { $0.isLetter || $0.isNumber }),
            summary.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
        else { throw VoiceServiceError.invalidCall }
        let args: [String: Any] = ["view": view.id, "action": "click", "x": x, "y": y, "summary": summary]
        let data = try JSONSerialization.data(withJSONObject: args)
        return "gesture " + String(decoding: data, as: UTF8.self)
    }

    private func unpack(_ response: String) throws -> String {
        guard response.first == "{" else { return response }
        guard let object = try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: String],
            object.count == 2, let op = object["op"], let value = object["value"],
            !op.isEmpty, !op.contains(where: \.isWhitespace)
        else { throw VoiceServiceError.invalidCall }
        if let step {
            if (step.available.contains(op) || op == "?") && value.isEmpty { return op }
            guard ["DONE", "BLOCKED"].contains(op) else { throw VoiceServiceError.invalidCall }
            return op + " " + value
        }
        guard names.contains(op) else { throw VoiceServiceError.invalidCall }
        if op == "steer" {
            guard let letter = value.first, VoiceSteering.Step.directions.contains(String(letter))
            else { throw VoiceServiceError.invalidCall }
            return value
        }
        if value.isEmpty { return op + " {}" }
        if value.hasPrefix("{") { return op + " " + value }
        if op == "gesture", value.hasPrefix("click ") { return try click(value) }
        let shorthand = [
            "visit_homepage": "host", "open": "target", "inspect": "app", "observe": "app",
            "type_text": "text", "press_key": "key", "ask": "question",
        ]
        guard let key = shorthand[op] else { throw VoiceServiceError.invalidCall }
        let fields = try JSONSerialization.data(withJSONObject: [key: value])
        return op + " " + String(decoding: fields, as: UTF8.self)
    }

    func read(_ output: [[String: Any]]) throws -> (VoiceCompletion, String) {
        var visible: [[String: Any]] = []
        for item in output {
            if item["type"] as? String == "reasoning" { continue }
            guard item["type"] as? String == "message", item["role"] as? String == "assistant",
                item["status"] == nil || item["status"] as? String == "completed"
            else { throw VoiceServiceError.invalidCall }
            if item["phase"] as? String == "commentary" {
                VoiceDiagnostics.record("directive_commentary")
                continue
            }
            guard item["phase"] == nil || item["phase"] is NSNull || item["phase"] as? String == "final_answer"
            else { throw VoiceServiceError.invalidCall }
            visible.append(item)
        }
        VoiceDiagnostics.record("directive_messages", count: visible.count)
        guard visible.count == 1, let message = visible.first,
            let content = message["content"] as? [[String: Any]], content.count == 1,
            let part = content.first, part["type"] as? String == "output_text",
            let response = (part["text"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
            (1...65_536).contains(response.utf8.count)
        else { throw VoiceServiceError.invalidCall }
        if let speechPrefix { return (try speechPrefix.read(response), "") }
        if response.first == "{",
            let object = try? JSONSerialization.jsonObject(with: Data(response.utf8)) as? [String: Any],
            object["commands"] != nil
        {
            guard allowsMultiple, object.count == 1, let rows = object["commands"] as? [[String: String]],
                !rows.isEmpty
            else { throw VoiceServiceError.invalidCall }
            var app: String?
            var replies: [VoiceCompletion] = []
            var progress = ""
            for (index, row) in rows.enumerated() {
                let data = try JSONSerialization.data(
                    withJSONObject: row, options: [.sortedKeys, .withoutEscapingSlashes])
                let (command, line) = try single(String(decoding: data, as: UTF8.self), app: &app)
                if rows.count > 1 {
                    try validate(command, first: index == 0, last: index == rows.count - 1)
                }
                replies.append(command)
                if index == 0 { progress = line }
            }
            var first = replies[0]
            first.following = Array(replies.dropFirst())
            return (first, progress)
        }
        var app: String?
        return try single(response, app: &app)
    }

    /// Validate the entire response before the first post. A reference obtained
    /// from an old view cannot authorize an action after that view was consumed.
    func validate(_ command: VoiceCompletion, first: Bool, last: Bool) throws {
        guard let tool = ConnectorLibrary.voiceTools.first(where: { $0.name == command.name }),
            let raw = try JSONSerialization.jsonObject(with: Data(command.arguments.utf8)) as? [String: Any],
            raw["approval"] == nil, raw["draft"] == nil, raw["steps"] == nil,
            !["steer", "confirm", "computer_commands", "preview_commands"].contains(command.name),
            first || (raw["view"] == nil && raw["element"] == nil && raw["within"] == nil && raw["after"] == nil),
            last || (!tool.isReadOnly && !tool.policy.requiresConfirmation && raw["picture"] as? Bool != true)
        else { throw VoiceServiceError.invalidCall }
        let native = try tool.arguments(raw)
        if command.name == "press_key" { _ = try KeyChord(native.text("key")) }
    }

    func single(_ response: String, app: inout String?) throws -> (VoiceCompletion, String) {
        let line = try unpack(response)
        guard !line.contains(where: \.isNewline) else { throw VoiceServiceError.invalidCall }
        VoiceDiagnostics.record("directive_line", count: response.first == "{" ? 1 : 0, bytes: line.utf8.count)

        let name: String
        var args: [String: Any]
        let fields = line.split(separator: " ", maxSplits: 1)
        guard let first = fields.first else { throw VoiceServiceError.invalidCall }
        let verb = String(first)
        let tail = fields.count == 2 ? String(fields[1]) : ""
        if VoiceSteering.Step.directions.contains(verb) {
            name = "steer"
            args = ["direction": verb]
            if let step {
                guard tail.isEmpty, step.available.contains(verb) else { throw VoiceServiceError.invalidCall }
            } else {
                guard (try? SteeringRegion(tail)) != nil else { throw VoiceServiceError.invalidCall }
                args["region"] = tail
            }
        } else if line == "?" {
            name = "inspect"
            args = [:]
        } else if verb == "DONE" || verb == "BLOCKED" {
            guard !tail.isEmpty, tail.utf8.count <= 8192 else { throw VoiceServiceError.invalidCall }
            name = "voice_reply"
            args = ["kind": verb == "DONE" ? "performed" : "blocked", "text": tail]
        } else {
            guard step == nil, !tail.isEmpty, verb != "steer",
                let decoded = try? JSONSerialization.jsonObject(with: Data(tail.utf8)) as? [String: Any]
            else { throw VoiceServiceError.invalidCall }
            name = verb
            args = decoded
        }
        guard names.contains(name) else { throw VoiceServiceError.invalidCall }
        if name == "open" {
            let target = args["target"] as? String
            app = target?.contains("/") == false ? target : nil
        } else if name == "type_text" || name == "press_key" {
            if let explicit = args["app"] as? String { app = explicit }
            if args["app"] == nil { args["app"] = app }
        }
        var say = ""
        if let raw = args.removeValue(forKey: "say") {
            guard let value = raw as? String, value.count <= 160, !value.contains(where: \.isNewline)
            else { throw VoiceServiceError.invalidCall }
            say = value
        }
        let data = try JSONSerialization.data(withJSONObject: args, options: [.withoutEscapingSlashes, .sortedKeys])
        return (
            .init(
                items: [.directive(operation: name, text: response)], callID: UUID().uuidString,
                name: name, arguments: String(decoding: data, as: UTF8.self)), say
        )
    }
}
