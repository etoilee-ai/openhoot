import Foundation
import OpenHootConnectorContracts

/// Text deltas already contain Unicode. Only LF completes an operation.
struct VoiceLineDecoder {
    private var buffer = ""
    private var count = 0

    mutating func feed(_ chunk: String) throws -> [String] {
        count += chunk.utf8.count
        guard count <= 65_536, !chunk.utf8.contains(13) else { throw VoiceServiceError.invalidCall }
        buffer += chunk
        var result: [String] = []
        while let end = buffer.firstIndex(of: "\n") {
            guard end != buffer.startIndex else { throw VoiceServiceError.invalidCall }
            result.append(String(buffer[..<end]))
            buffer.removeSubrange(...end)
        }
        return result
    }

    func finish() throws {
        guard count > 0, buffer.isEmpty else { throw VoiceServiceError.incomplete }
    }
}

/// Translate one framed instruction into the same grammar as the JSON device.
/// Only keys, text, an initial app launch and strokes can release predictable input.
struct VoiceLineParser {
    let directive: VoiceDirective
    private var app: String?
    private var first = true
    private(set) var terminal = false
    private(set) var destination: String?

    init(directive: VoiceDirective) { self.directive = directive }

    private struct Pixel: Equatable {
        let x: Int
        let y: Int

        init(_ pair: Substring) throws {
            let xy = pair.split(separator: ",", omittingEmptySubsequences: false)
            guard xy.count == 2,
                xy.allSatisfy({ (1...4).contains($0.utf8.count) && $0.utf8.allSatisfy { (48...57).contains($0) } }),
                let x = Int(xy[0]), let y = Int(xy[1]), x < 1600, y < 1600
            else { throw VoiceServiceError.invalidCall }
            self.x = x
            self.y = y
        }
    }

    // A move only specifies a target. No button is physically down while we wait for a line.
    private var pointer: Pixel?
    private var held: [Pixel] = []
    private var drawing = false
    var pendingPointer: Bool { pointer != nil || !held.isEmpty }

    private mutating func gesture(_ operation: String, _ value: String) throws -> [String: Any]? {
        guard first || drawing, directive.names.contains("gesture") else { throw VoiceServiceError.invalidCall }
        guard let view = directive.clickSurface?.view else {
            VoiceDiagnostics.record("line_missing_view", tool: "gesture")
            throw VoiceServiceError.invalidCall
        }
        guard held.isEmpty || operation == "move" || operation == "release" else { throw VoiceServiceError.invalidCall }
        let left = value.isEmpty || value == "left"
        var fields = value.split(separator: " ")
        var args: [String: Any] = ["view": view.id]
        let points: [Pixel]
        var action = operation
        switch operation {
        case "move":
            // A speed hint never overrides the native drag cadence or its per-segment checks.
            if fields.count == 2 {
                guard let speed = Double(fields.removeLast()), speed.isFinite, speed >= 1
                else { throw VoiceServiceError.invalidCall }
            }
            guard fields.count == 1 else { throw VoiceServiceError.invalidCall }
            let point = try Pixel(fields[0])
            if held.isEmpty {
                pointer = point
            } else {
                guard held.count < 66, held.last != point else { throw VoiceServiceError.invalidCall }
                held.append(point)
            }
            return nil
        case "hold" where left, "drag" where left:
            guard let pointer else { throw VoiceServiceError.invalidCall }
            held = [pointer]
            self.pointer = nil
            return nil
        case "release":
            guard left, held.count >= 2 else { throw VoiceServiceError.invalidCall }
            points = held
            held = []
            action = "drag"
        case "click" where left:
            guard let pointer else { throw VoiceServiceError.invalidCall }
            points = [pointer]
        case "drag", "click", "scroll":
            if action == "scroll" {
                guard fields.count == 2, let lines = Int(fields.removeLast()), (-12...12).contains(lines), lines != 0
                else { throw VoiceServiceError.invalidCall }
                args["lines"] = lines
            }
            guard action == "drag" ? (2...66).contains(fields.count) : fields.count == 1 else {
                throw VoiceServiceError.invalidCall
            }
            points = try fields.map(Pixel.init)
        default: throw VoiceServiceError.invalidCall
        }
        pointer = nil
        args["x"] = points[0].x
        args["y"] = points[0].y
        args["action"] = action
        args["summary"] = action == "drag" ? "Draw a continuous path in the current view" : "Use the visible target"
        if action == "drag", let end = points.last {
            guard !zip(points, points.dropFirst()).contains(where: { $0 == $1 }) else {
                throw VoiceServiceError.invalidCall
            }
            args["end_x"] = end.x
            args["end_y"] = end.y
            if points.count > 2 {
                args["path"] = points.dropFirst().dropLast().map { "\($0.x),\($0.y)" }.joined(separator: " ")
            }
            drawing = true
        } else {
            guard first else { throw VoiceServiceError.invalidCall }
            terminal = true
        }
        return args
    }

    mutating func parse(_ line: String) throws -> VoiceCompletion {
        guard !terminal, directive.step == nil, directive.allowsMultiple,
            !line.isEmpty, !line.contains(where: \.isNewline), !line.contains("\t")
        else { throw VoiceServiceError.invalidCall }
        let fields = line.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        guard let field = fields.first else { throw VoiceServiceError.invalidCall }
        var op = String(field)
        var value = fields.count == 2 ? String(fields[1]) : ""
        var args: [String: Any] = [:]
        let previous = app
        if op.hasSuffix("(left)") {
            op.removeLast(6)
            guard fields.count == 1, ["click", "drag", "hold", "release"].contains(op)
            else { throw VoiceServiceError.invalidCall }
        }
        guard !pendingPointer || ["move", "click", "drag", "hold", "release", "scroll"].contains(op)
        else { throw VoiceServiceError.invalidCall }
        switch op {
        case "open":
            guard first, !value.isEmpty, !value.hasPrefix("~"), !value.contains("/"), !value.contains(":")
            else { throw VoiceServiceError.invalidCall }
            args["target"] = value
        case "text":
            guard !value.isEmpty else { throw VoiceServiceError.invalidCall }
            op = "type_text"
            args["text"] = value
        case "hotkey", "press":
            let key = try KeyChord(value)
            guard !["up", "down", "left", "right"].contains(key.key) else { throw VoiceServiceError.invalidCall }
            op = "press_key"
            args["key"] = value
        case "click" where value.hasPrefix("#"), "focus", "select":
            guard first, !pendingPointer else { throw VoiceServiceError.invalidCall }
            args["element"] = try directive.control(value)
            args["action"] = op == "click" ? "press" : op
            op = "act"
            terminal = true
        case "move", "click", "drag", "hold", "release", "scroll":
            guard let gesture = try gesture(op, value) else {
                return .init(items: [], callID: UUID().uuidString, name: "move", arguments: "{}")
            }
            args = gesture
            op = "gesture"
        case "inspect":
            // A trailing bare inspect asks for the evidence the harness already collects.
            // Like finish it ends generation without queuing another operation.
            guard first || fields.count == 1 else { throw VoiceServiceError.invalidCall }
            terminal = true
        case "observe", "visit_homepage", "ask", "steer":
            guard first else { throw VoiceServiceError.invalidCall }
            terminal = true
        case "finish", "answer", "blocked":
            guard !value.isEmpty else { throw VoiceServiceError.invalidCall }
            args["kind"] = op == "finish" ? "performed" : op
            args["text"] = value
            op = "voice_reply"
            terminal = true
        default: throw VoiceServiceError.invalidCall
        }
        guard directive.names.contains(op), !drawing || op == "gesture" || op == "voice_reply"
        else { throw VoiceServiceError.invalidCall }
        if !args.isEmpty {
            value = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        }
        let row = try JSONSerialization.data(withJSONObject: ["op": op, "value": value], options: [.sortedKeys])
        let (command, _) = try directive.single(String(decoding: row, as: UTF8.self), app: &app)
        guard command.name == op, first || previous == app else { throw VoiceServiceError.invalidCall }
        if !terminal && op != "gesture" { try directive.validate(command, first: first, last: false) }
        destination = app ?? directive.clickSurface?.view?.app
        first = false
        return command
    }
}
