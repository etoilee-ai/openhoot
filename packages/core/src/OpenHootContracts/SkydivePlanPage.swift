import Foundation

/// Internal snapshot data. Labels and states travel separately so a control's
/// name can never forge a state, a second row, or another action's reference.
package struct SkydivePlanPage: Codable, Sendable {
    package struct Control: Codable, Sendable {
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

    package init(text: String, controls: [Control], complete: Bool) {
        self.text = text
        self.controls = controls
        self.complete = complete
    }

    /// Fresh snapshot IDs alone do not establish an effect. Compare adjacent
    /// observations so returning to a previously seen view still counts as a change.
    package func sameBindings(as other: Self) -> Bool {
        controls.elementsEqual(other.controls) {
            $0.role == $1.role && $0.label == $1.label && $0.states == $1.states && $0.center == $1.center
        }
    }
}
