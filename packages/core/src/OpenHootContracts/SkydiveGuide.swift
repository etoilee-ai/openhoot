import CryptoKit
import Foundation

/// Local structural evidence. No control values, target references, screenshots or raw URLs.
package struct SkydiveAffordance: Codable, Sendable, Hashable {
    package let role: String
    package let label: String
    package let shortcut: String?
    package let region: String?

    package init?(role: String, label: String, shortcut: String? = nil, region: String? = nil) {
        guard SkydiveMemory.Role(rawValue: role) != nil,
            Self.safe(label, limit: 48),
            shortcut.map({ Self.safe($0, limit: 32) }) ?? true,
            region.map({ Self.safe($0, limit: 32) }) ?? true
        else { return nil }
        self.role = role
        self.label = label
        self.shortcut = shortcut
        self.region = region
    }

    // Loading a guide can validate hundreds of controls. Compile this filter
    // once, and decline to store anything if the filter isn't available.
    private static let sensitive = try? NSRegularExpression(
        pattern: #"https?:|file:|www\.|@|[\\/]|[?&][\w.-]+=|\d{6,}|[a-f0-9]{24}|\b(?:bearer|sk-|ghp_|password:)"#,
        options: .caseInsensitive)

    static func safe(_ value: String, limit: Int) -> Bool {
        guard let sensitive else { return false }
        return !value.isEmpty && value.utf8.count <= limit * 4 && value.count <= limit
            && value.trimmingCharacters(in: .whitespacesAndNewlines) == value
            && value.rangeOfCharacter(from: .controlCharacters) == nil
            && sensitive.firstMatch(in: value, range: NSRange(location: 0, length: value.utf16.count)) == nil
    }

    package var valid: Bool {
        Self(role: role, label: label, shortcut: shortcut, region: region) != nil
    }
}

package struct SkydiveSurfaceInfo: Codable, Sendable, Equatable {
    /// App-wide native shortcuts. Never a source of focus or input authority.
    package static let menuPage = "menu"
    package enum Kind: String, Codable, Sendable { case desktop, browser, web }
    package let scope: String
    package let name: String
    package let page: String
    package let revision: String
    package let kind: Kind
    package let controls: [SkydiveAffordance]
    package let demonstration: SkydiveAffordance?
    package let transient: Bool

    package init(
        scope: String, name: String, page: String, revision: String, kind: Kind,
        controls: [SkydiveAffordance] = [], demonstration: SkydiveAffordance? = nil, transient: Bool = false
    ) {
        self.scope = scope
        self.name = name
        self.page = page
        self.revision = revision
        self.kind = kind
        self.controls = Array(controls.prefix(48))
        self.demonstration = demonstration
        self.transient = transient
    }

    private static let hex = Array("0123456789abcdef".utf8)
    private static let pageID = try? NSRegularExpression(pattern: #"\A[\w.:-]{1,96}\z"#)
    private static let revisionID = try? NSRegularExpression(pattern: #"\A[\w. +()-]{0,96}\z"#)

    package static func digest(_ value: String) -> String {
        var bytes = [UInt8]()
        bytes.reserveCapacity(64)
        for byte in SHA256.hash(data: Data(value.utf8)) {
            bytes.append(hex[Int(byte >> 4)])
            bytes.append(hex[Int(byte & 15)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    fileprivate static func isDigest(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    static func validIdentity(_ scope: String, _ name: String, _ page: String, _ revision: String) -> Bool {
        isDigest(scope) && SkydiveAffordance.safe(name, limit: 72)
            && pageID?.firstMatch(in: page, range: NSRange(location: 0, length: page.utf16.count)) != nil
            && revisionID?.firstMatch(in: revision, range: NSRange(location: 0, length: revision.utf16.count)) != nil
    }

    package var valid: Bool {
        if page == Self.menuPage {
            guard kind == .desktop, !transient, demonstration == nil, !controls.isEmpty,
                controls.allSatisfy({ $0.role == "menuitem" && $0.region == "menu" && $0.shortcut != nil })
            else { return false }
        }
        return Self.validIdentity(scope, name, page, revision) && controls.count <= 48
            && controls.allSatisfy(\.valid) && demonstration?.valid != false
    }
}

/// Learned instructions are data. A step cannot contain executable text, a ref or a coordinate.
/// A type step has a single implicit slot populated only from the current finalized utterance.
package struct SkydiveGuideRecord: Codable, Sendable, Identifiable, Equatable {
    package enum Kind: String, Codable, Sendable { case capability, skill, demonstration }
    package enum Status: String, Codable, Sendable { case discovered, verified, practiced, review }
    package enum Issue: String, Codable, Sendable {
        case missing, ambiguous, changed, timedOut, denied, uncertain, corrected
    }
    package struct Step: Codable, Sendable, Equatable {
        package let operation: String
        package let control: SkydiveAffordance
        package let state: String?
        package init(operation: String, control: SkydiveAffordance, state: String? = nil) {
            self.operation = operation
            self.control = control
            self.state = state
        }
    }

    package let id: UUID
    package let scope: String
    package let name: String
    package let page: String
    package var revision: String
    package let kind: Kind
    package var control: SkydiveAffordance
    package var steps: [Step]
    package var successes: Int
    package var failures: Int
    package var uses: Int
    package var updated: Int
    package var status: Status
    package var effect: String?
    package var issue: Issue?
    package var failedStep: Int?
    package var alternativeID: UUID?
    package var semantic: String?
    // Salted fingerprints of command patterns. Never store a dictated value.
    package var intent: String?
    package var prefix: Int?
    package var suffix: Int?
    package var previous: String?

    package init(
        id: UUID = UUID(), scope: String, name: String, page: String, revision: String, kind: Kind,
        control: SkydiveAffordance, steps: [Step] = [], successes: Int = 0, failures: Int = 0,
        uses: Int = 0, updated: Int = Int(Date.now.timeIntervalSince1970), status: Status = .discovered,
        effect: String? = nil, issue: Issue? = nil, semantic: String? = nil,
        intent: String? = nil, prefix: Int? = nil, suffix: Int? = nil, previous: String? = nil
    ) {
        self.id = id
        self.scope = scope
        self.name = name
        self.page = page
        self.revision = revision
        self.kind = kind
        self.control = control
        self.steps = steps
        self.successes = successes
        self.failures = failures
        self.uses = uses
        self.updated = updated
        self.status = status
        self.effect = effect
        self.issue = issue
        self.semantic = semantic
        self.intent = intent
        self.prefix = prefix
        self.suffix = suffix
        self.previous = previous
    }

    package var searchText: String {
        [
            name, control.label, control.role, control.shortcut, control.region, semantic, kind.rawValue,
            status.rawValue, issue?.rawValue, effect, steps.map { $0.control.label }.joined(separator: " "),
        ]
        .compactMap { $0 }.joined(separator: " ")
    }

    package func validated() -> Bool {
        guard SkydiveSurfaceInfo.validIdentity(scope, name, page, revision), control.valid,
            (0...16).contains(steps.count), (kind == .skill) == !steps.isEmpty,
            failedStep.map({ $0 > 0 && $0 <= steps.count && issue != nil }) ?? true,
            alternativeID != id,
            [successes, failures, uses].allSatisfy({ (0...1_000_000).contains($0) }),
            (0...253_402_300_799).contains(updated),
            semantic.map({ SkydiveAffordance.safe($0, limit: 64) }) ?? true,
            effect.map({ SkydiveMemory.Role(rawValue: $0) != nil }) ?? true,
            [intent, previous].compactMap({ $0 }).allSatisfy(SkydiveSurfaceInfo.isDigest),
            (prefix == nil) == (suffix == nil),
            [prefix, suffix].compactMap({ $0 }).allSatisfy({ (0...256).contains($0) })
        else { return false }
        return steps.allSatisfy {
            ["click", "check", "type", "expect", "until"].contains($0.operation) && $0.control.valid
                && ($0.state == nil || SkydivePlanWait.states.contains($0.state ?? ""))
        }
    }
}

/// Closed classifications avoid persisting arbitrary text from a page or an observer.
package struct SkydiveControlTag: Codable, Sendable {
    package enum Category: String, Codable, Sendable, CaseIterable {
        case search, navigation, settings, help, filter, sort, edit, view, create, share, export, importData
        case select, format, history, account, tools, zoom, undo, redo, open, save, close, preferences
    }
    package let index: Int
    package let category: Category

    package init(index: Int, category: Category) {
        self.index = index
        self.category = category
    }
}
