import Foundation

/// A read-only planner can propose dependencies, never labels, arguments or action references.
package struct SkydivePlanOutline: Decodable, Sendable {
    package typealias Role = SkydiveMemory.Role
    package enum Operation: String, Decodable, CaseIterable, Sendable { case click, check, type, expect, until }
    package struct Step: Decodable, Sendable {
        package let op: Operation
        package let role: Role
        package let state: String
    }
    package let steps: [Step]
}

/// A wake-up condition for a scoped read. Never an action or a source of references.
package struct SkydivePlanWait: Codable, Sendable, Equatable {
    package static let states = ["focused", "selected", "checked", "expanded", "collapsed", "empty"]
    package let role: String
    package let label: String
    package let state: String?
    package private(set) var timeoutMilliseconds: Int

    /// A button may reveal a new editor without exposing its name in advance.
    /// Keep only the old selector, never a stale reference or the field's value.
    private struct FocusTransfer: Codable, Sendable, Equatable {
        let previousRole: String
        let previousLabel: String
    }
    private var transfer: FocusTransfer?
    package var waitsForEditor: Bool { transfer != nil }

    package init(role: String, label: String, state: String?, timeoutMilliseconds: Int) {
        self.role = role
        self.label = label
        self.state = state
        self.timeoutMilliseconds = timeoutMilliseconds
    }

    package init?(editorRole: String, after page: SkydivePlanPage, timeoutMilliseconds: Int) {
        let editors = page.focusedEditors
        guard editors.count <= 1, page.complete || !editors.isEmpty else { return nil }
        self.init(role: editorRole, label: "", state: "focused", timeoutMilliseconds: timeoutMilliseconds)
        transfer = .init(previousRole: editors.first?.role ?? "", previousLabel: editors.first?.label ?? "")
        guard isValid else { return nil }
    }

    package func withTimeout(_ milliseconds: Int) -> Self {
        var copy = self
        copy.timeoutMilliseconds = milliseconds
        return copy
    }

    package func matchesEditor(role: String, label: String) -> Bool {
        guard let transfer, SkydivePlanPage.Control.editorRoles.contains(role),
            self.role.isEmpty || self.role == role
        else { return false }
        return transfer.previousRole != role || transfer.previousLabel != label
    }

    package var isValid: Bool {
        guard (1...2000).contains(timeoutMilliseconds) else { return false }
        if let transfer {
            let roles = SkydivePlanPage.Control.editorRoles
            guard label.isEmpty, state == "focused", role.isEmpty || roles.contains(role) else { return false }
            if transfer.previousRole.isEmpty { return transfer.previousLabel.isEmpty }
            return roles.contains(transfer.previousRole)
                && (transfer.previousLabel.isEmpty
                    || Self.validSelector(role: transfer.previousRole, label: transfer.previousLabel, state: nil))
        }
        return Self.validSelector(role: role, label: label, state: state)
    }

    package static func validSelector(role: String, label: String, state: String?) -> Bool {
        role.wholeMatch(of: #/[a-zA-Z][a-zA-Z0-9_-]{0,31}/#) != nil
            && label.count <= 96 && !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && label.rangeOfCharacter(from: .controlCharacters) == nil
            && (state == nil || Self.states.contains(state ?? ""))
    }
}

/// Internal snapshot data. Labels and states travel separately so a control's
/// name can never forge a state, a second row, or another action's reference.
package struct SkydivePlanPage: Codable, Sendable {
    package struct Control: Codable, Sendable {
        package static let editorRoles: Set<String> = ["textfield", "textarea", "combobox", "searchfield"]
        package static let scrollRoles: Set<String> = ["scrollarea", "list", "table", "outline"]

        package let ref: String
        package let role: String
        package let label: String
        package let states: [String]
        package let center: [Int32]?

        package init(ref: String, role: String, label: String, states: [String] = [], center: [Int32]? = nil) {
            self.ref = ref
            self.role = role
            self.label = label
            self.states = states
            self.center = center
        }
    }

    package let text: String
    package let controls: [Control]
    package let complete: Bool
    package let focusID: UUID?
    package let waitMilliseconds: Int?

    package init(
        text: String, controls: [Control], complete: Bool, focusID: UUID? = nil, waitMilliseconds: Int? = nil
    ) {
        self.text = text
        self.controls = controls
        self.complete = complete
        self.focusID = focusID
        self.waitMilliseconds = waitMilliseconds
    }

    fileprivate var focusedEditors: [Control] {
        controls.filter { $0.states.contains("focused") && Control.editorRoles.contains($0.role) }
    }

    package func satisfies(_ wait: SkydivePlanWait) -> Bool {
        if wait.waitsForEditor {
            let editors = focusedEditors
            guard editors.count == 1, let editor = editors.first, editor.states.contains("empty"),
                !editor.states.contains("ambiguous")
            else { return false }
            return wait.matchesEditor(role: editor.role, label: editor.label)
        }
        let matches = controls.filter { $0.role == wait.role && $0.label == wait.label }
        guard matches.count == 1, let control = matches.first, !control.states.contains("ambiguous") else {
            return false
        }
        return wait.state.map { control.states.contains($0) } ?? true
    }

    /// Fresh snapshot IDs alone do not establish an effect. Compare adjacent
    /// observations so returning to a previously seen view still counts as a change.
    package func sameBindings(as other: Self) -> Bool {
        controls.elementsEqual(other.controls) {
            $0.role == $1.role && $0.label == $1.label && $0.states == $1.states && $0.center == $1.center
        }
    }
}
