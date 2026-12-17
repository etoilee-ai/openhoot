import CoreFoundation
import Foundation
import Observation

/// The same declarations drive discovery, argument validation, and native confirmation.
package struct LocalConnectorTool: Codable, Equatable, Sendable {
    package let name: String
    package let display: ConnectorActionCopy
    package let description: String
    package let inputSchema: ConnectorToolInput
    private let requiresConfirmation: Bool
    private let destructive: Bool
    private let readOnly: Bool
    /// A direct provider mutation can issue a receipt even when it needs no confirmation card.
    package let recordsDirectWrite: Bool?

    package var isReadOnly: Bool { readOnly }
    package var policy: ConnectorActionPolicy { .init(requiresConfirmation: requiresConfirmation) }

    package var schema: [String: Any] {
        [
            "name": name, "description": description, "inputSchema": inputSchema.schema,
            "annotations": ["readOnlyHint": readOnly, "destructiveHint": destructive],
            "_meta": policy.metadata,
        ]
    }

    private func acceptsKeys(_ raw: [String: Any]) -> Bool {
        raw.keys.allSatisfy { inputSchema.properties[$0] != nil } && inputSchema.required.allSatisfy { raw[$0] != nil }
    }

    package func arguments(_ raw: [String: Any]) throws -> LocalToolArguments {
        guard acceptsKeys(raw) else {
            throw LocalToolError("Invalid arguments for \(name). Check the required and supported fields.")
        }
        var result = LocalToolArguments()
        for (key, field) in inputSchema.properties {
            guard let value = raw[key] ?? field.default?.value else { continue }
            switch field.type {
            case .string:
                guard let string = value as? String,
                    string.unicodeScalars.count <= (field.maxLength ?? .max),
                    string.unicodeScalars.count >= (field.minLength ?? 0),
                    (field.minLength ?? 0) == 0 || !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                else { throw LocalToolError("Invalid text for \(key).") }
                if let choices = field.enum, !choices.contains(string) {
                    throw LocalToolError("Choose one of \(choices.joined(separator: ", ")) for \(key).")
                }
                result.strings[key] = string
            case .integer:
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                    let integer = value as? Int
                else { throw LocalToolError("Invalid integer for \(key).") }
                guard field.contains(Double(integer)) else {
                    throw LocalToolError("Invalid integer for \(key). " + field.description)
                }
                result.integers[key] = integer
            case .number:
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                    field.contains(number.doubleValue)
                else { throw LocalToolError("Invalid number for \(key).") }
                result.numbers[key] = number.doubleValue
            case .boolean:
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else {
                    throw LocalToolError("Invalid boolean for \(key).")
                }
                result.flags[key] = number.boolValue
            }
        }
        return result
    }
}

package struct LocalToolArguments: Sendable {
    /// Set after schema validation by the in-process voice caller. This is
    /// never an input field or part of the JSON representation.
    package var continuousVoice = false
    package fileprivate(set) var strings: [String: String] = [:]
    package fileprivate(set) var integers: [String: Int] = [:]
    package fileprivate(set) var numbers: [String: Double] = [:]
    package fileprivate(set) var flags: [String: Bool] = [:]

    package var jsonObject: [String: Any] {
        var object: [String: Any] = strings
        for (key, value) in integers { object[key] = value }
        for (key, value) in numbers { object[key] = value }
        for (key, value) in flags { object[key] = value }
        return object
    }

    /// The only app input a draft may propose is scrolling an already observed
    /// element into view. No menu, focus change, value, fallback click or batch.
    package func draftNavigation(_ name: String) throws -> Int? {
        guard let revision = integers["draft"] else { return nil }
        guard revision > 0, name == "act", strings["action"] == "scroll_to",
            strings["element"] != nil, strings.count == 2, integers.count == 1,
            numbers.isEmpty, flags.isEmpty
        else { throw LocalToolError("A speech draft can only scroll one element into view.") }
        return revision
    }

    package func text(_ key: String) throws -> String {
        guard let value = strings[key] else { throw LocalToolError("Missing \(key).") }
        return value
    }
}

package struct LocalToolError: LocalizedError, Sendable {
    package let errorDescription: String?
    package init(_ description: String) { errorDescription = description }
}

/// Local input invalidated the target. The voice session can wait and re-observe it.
package protocol LocalInputInterruption: Error {
    var userInput: Bool { get }
}

/// The native app may have performed the write before its reply was lost.
package struct LocalToolOutcomeUnknown: LocalizedError, Sendable, LocalInputInterruption {
    package let errorDescription: String?
    package let userInput: Bool
    package init(_ detail: String, userInput: Bool = false) {
        self.userInput = userInput
        errorDescription = "Could not verify the change. Check the destination before retrying. " + detail
    }
}

/// Only approval authorizes the prepared action. A different reply goes back to the task.
package enum LocalActionDecision: Equatable, Sendable {
    case approved
    case declined(userReply: String?)
    case reply(String)
}

package struct LocalActionReview: Sendable {
    package let title: String
    package let confirmTitle: String
    package let detail: String
    package let sections: [ConnectorReviewSection]?

    package init(title: String, detail: String) {
        self.title = title
        confirmTitle = title
        self.detail = detail
        sections = nil
    }

    package init(title: String, sections: [ConnectorReviewSection], confirmTitle: String? = nil) {
        self.title = title
        self.confirmTitle = confirmTitle ?? title
        self.sections = sections
        detail = ConnectorReviewSection.summary(sections)
    }
}

package typealias LocalAccessCheck = @Sendable () throws -> Void

/// Preparation resolves the exact native object and returns its review. Only the commit closure may mutate it.
package struct LocalToolMutation: Sendable {
    package let review: LocalActionReview
    package let reviewedOutput: @Sendable (@escaping LocalAccessCheck) async throws -> LocalToolOutput

    package init(
        review: LocalActionReview, commit: @escaping @Sendable (@escaping LocalAccessCheck) async throws -> Data
    ) {
        self.review = review
        self.reviewedOutput = { check in LocalToolOutput(data: try await commit(check)) }
    }

    package init(
        reviewWithPictures review: LocalActionReview,
        commit: @escaping @Sendable (@escaping LocalAccessCheck) async throws -> LocalToolOutput
    ) {
        self.review = review
        self.reviewedOutput = commit
    }

    package func commit(_ check: @escaping LocalAccessCheck) async throws -> Data {
        try await reviewedOutput(check).data
    }
}

package protocol LocalToolDevice: Sendable {
    /// Before every call: refuses when this Mac has not granted what the tools need.
    func checkAccess() async throws
    /// Runs an action that needs no review. Check access on the destination actor before a side effect.
    func perform(_ tool: String, _ arguments: LocalToolArguments, check: LocalAccessCheck) async throws -> Data
    /// `perform` with the pictures a tool returns next to its text; a device without pictures keeps
    /// the default.
    func output(_ tool: String, _ arguments: LocalToolArguments, check: LocalAccessCheck)
        async throws -> LocalToolOutput
    func prepare(_ tool: String, _ arguments: LocalToolArguments) async throws -> LocalToolMutation
}

/// This path belongs to a locally started voice conversation. A nil result means
/// the native device requires review and has performed no action.
package protocol VoiceGestureDevice: LocalToolDevice {
    func voiceGesture(_ arguments: LocalToolArguments, check: LocalAccessCheck) async throws -> LocalToolOutput?
}

extension LocalToolDevice {
    package func output(_ tool: String, _ arguments: LocalToolArguments, check: LocalAccessCheck)
        async throws -> LocalToolOutput
    {
        LocalToolOutput(data: try await perform(tool, arguments, check: check))
    }
}

/// What a tool that needs no review returns: its text, and pictures the agent sees with it (MCP
/// image content), such as a window as it looks.
package struct LocalToolOutput: Sendable {
    package let data: Data
    package let pictures: [LocalToolPicture]

    /// A partial operation or a reply on a confirmation card is never proof of completion.
    package enum Outcome: Sendable {
        case returned, interrupted, userInput, reply, declined
        /// The verified surface changed before input. This result only supplies a new picture.
        case refreshed
    }
    package let outcome: Outcome

    package init(data: Data, pictures: [LocalToolPicture] = [], outcome: Outcome = .returned) {
        self.data = data
        self.pictures = pictures
        self.outcome = outcome
    }
}

package struct LocalToolPicture: Equatable, Sendable {
    package let data: Data
    package let mimeType: String

    /// A local, single-use binding for in-process input. Never reconstruct it
    /// from text that may have come from a web page or from the model.
    package struct View: Sendable, Equatable {
        package let id: String
        package let app: String

        package let window: UInt32?

        /// The local capture compared the scene immediately before and after one input.
        /// This is not inferred from model text or serialized to a remote connector.
        package let changed: Bool?

        package init(id: String, app: String, window: UInt32? = nil, changed: Bool? = nil) {
            self.id = id
            self.app = app
            self.window = window
            self.changed = changed
        }
    }

    package let view: View?

    package init(data: Data, mimeType: String, view: View? = nil) {
        self.data = data
        self.mimeType = mimeType
        self.view = view
    }
}
