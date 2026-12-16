import CoreGraphics
import Foundation
import OpenHootConnectorContracts

/// Each view owns one ordered stream. Updates may arrive in multiple tool calls, but no
/// mutation becomes eligible until a whole batch validates and the open command is sealed.
struct DesktopCommands: Sendable {
    struct Command: Equatable, Sendable {
        enum Action: Equatable, Sendable {
            case element(ActStep)
            case type(element: String, text: String)
            case key(element: String, chord: KeyChord)
            case move(CGPoint)
            case ink([CGPoint])
            case wait(Int)
        }
        let id: String
        let action: Action

        var mayNavigate: Bool {
            switch action {
            case .key: true
            case .element(let step): ["press", "select", "show_menu"].contains(step.action)
            default: false
            }
        }
    }

    private struct Update: Decodable, Sendable {
        enum Phase: String, Decodable, Sendable { case begin, delta, ready, cancelled }
        let id: String
        let phase: Phase
        let action: String?
        let element: String?
        var text: String?
        let key: String?
        let x: Int?
        let y: Int?
        let ms: Int?

        var noArguments: Bool {
            action == nil && element == nil && text == nil && key == nil && x == nil && y == nil && ms == nil
        }
    }

    private struct Draft: Sendable {
        var begin: Update
        var path: [CGPoint]

        init(_ update: Update, in view: DesktopView) throws {
            guard let action = update.action,
                ActStep.actions.contains(action) || ["type", "key", "move", "ink", "wait"].contains(action)
            else { throw invalid }
            let targeting = ActStep.actions.contains(action) || action == "type" || action == "key"
            if targeting {
                guard let element = update.element, (2...16).contains(element.utf8.count),
                    element.first == "e", element.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber })
                else { throw invalid }
            } else if update.element != nil {
                throw invalid
            }
            guard (action == "key") == (update.key != nil), (action == "wait") == (update.ms != nil),
                update.text == nil || action == "type" || action == "set_value"
            else { throw invalid }
            if let duration = update.ms, !(1...1_000).contains(duration) { throw invalid }
            if let key = update.key { _ = try KeyChord(key) }
            if action == "move" || action == "ink" {
                guard let x = update.x, let y = update.y else { throw invalid }
                path = [try view.point(x: x, y: y)]
            } else {
                guard update.x == nil, update.y == nil else { throw invalid }
                path = []
            }
            begin = update
        }

        mutating func append(_ update: Update, in view: DesktopView) throws {
            guard update.action == nil, update.element == nil, update.key == nil, update.ms == nil else {
                throw invalid
            }
            if begin.action == "ink" {
                guard let x = update.x, let y = update.y, update.text == nil, path.count < 96 else { throw invalid }
                path.append(try view.point(x: x, y: y))
            } else {
                guard begin.action == "type" || begin.action == "set_value",
                    let text = update.text, update.x == nil, update.y == nil
                else { throw invalid }
                begin.text = (begin.text ?? "") + text
            }
        }

        func seal() throws -> Command {
            let operation: Command.Action
            switch begin.action {
            case "ink":
                guard path.count >= 2 else { throw invalid }
                operation = .ink(path)
            case "move":
                guard let first = path.first else { throw invalid }
                operation = .move(first)
            case "wait":
                guard let ms = begin.ms else { throw invalid }
                operation = .wait(ms)
            case "key":
                guard let element = begin.element, let key = begin.key else { throw invalid }
                operation = .key(element: element, chord: try KeyChord(key))
            case "type":
                guard let element = begin.element, let text = begin.text, !text.isEmpty else { throw invalid }
                operation = .type(element: element, text: text)
            default:
                guard let element = begin.element, let action = begin.action, ActStep.actions.contains(action),
                    action != "set_value" || begin.text != nil
                else { throw invalid }
                operation = .element(.init(element: element, action: action, value: begin.text))
            }
            return Command(id: begin.id, action: operation)
        }
    }

    let viewID: String
    private(set) var nextBatch = 1
    private var draft: Draft?
    private var messages = 0
    private var bytes = 0
    private var staged: [Command] = []
    private var ids: Set<String> = []
    private var committed = false
    var preview: [CGPoint] { draft?.path ?? [] }
    private static let invalid = LocalToolError(
        "Invalid command stream. Check IDs, ordering, references and arguments. Nothing in this batch ran.")

    init(viewID: String) { self.viewID = viewID }

    /// Preview has no path to the native executor. A ready write, even alongside a valid
    /// drawing, rejects this whole update and leaves the original state untouched.
    mutating func preview(batch: Int, updates: String, for view: DesktopView) throws -> [[CGPoint]] {
        var copy = self
        let commands = try copy.accept(batch: batch, updates: updates, for: view)
        var paths: [[CGPoint]] = []
        for command in commands {
            switch command.action {
            case .move(let point): paths.append([point])
            case .ink(let path): paths.append(path)
            default: throw LocalToolError("Only an overlay preview is allowed here. Use computer_commands for review.")
            }
        }
        if !copy.preview.isEmpty { paths.append(copy.preview) }
        if copy.committed {
            copy.committed = false
            copy.staged.removeAll()
        }
        self = copy
        return paths
    }

    /// Apply to a copy so a malformed suffix cannot commit a prefix or advance the sequence.
    mutating func accept(batch: Int, updates: String, for view: DesktopView) throws -> [Command] {
        guard view.id == viewID, !committed else { throw DesktopView.stale }
        guard batch == nextBatch else { throw LocalToolError("Out of order. Expected batch \(nextBatch).") }
        let data = Data(updates.utf8)
        let keys: Set<String> = ["id", "phase", "action", "element", "text", "key", "x", "y", "ms"]
        guard bytes + data.count <= 32_768,
            let raw = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
            !raw.isEmpty, messages + raw.count <= 128,
            raw.allSatisfy({ Set($0.keys).isSubset(of: keys) && !$0.values.contains(where: { $0 is NSNull }) }),
            let values = try? JSONDecoder().decode([Update].self, from: data)
        else { throw Self.invalid }
        var copy = self
        for value in values { try copy.apply(value, view: view) }
        copy.nextBatch += 1
        copy.bytes += data.count
        copy.messages += values.count
        if copy.draft == nil, !copy.staged.isEmpty { copy.committed = true }
        self = copy
        return committed ? staged : []
    }

    private mutating func apply(_ update: Update, view: DesktopView) throws {
        if var current = draft {
            guard current.begin.id == update.id else { throw Self.invalid }
            switch update.phase {
            case .begin: throw Self.invalid
            case .delta:
                try current.append(update, in: view)
                draft = current
            case .cancelled:
                guard update.noArguments else { throw Self.invalid }
                staged.removeAll()
                draft = nil
            case .ready:
                guard update.noArguments else { throw Self.invalid }
                staged.append(try current.seal())
                draft = nil
            }
        } else {
            guard (1...48).contains(update.id.utf8.count), ids.insert(update.id).inserted,
                update.id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }),
                update.phase == .begin || update.phase == .ready, staged.count < 12,
                staged.last?.mayNavigate != true
            else { throw Self.invalid }
            let next = try Draft(update, in: view)
            if update.phase == .begin { draft = next } else { staged.append(try next.seal()) }
        }
    }
}
