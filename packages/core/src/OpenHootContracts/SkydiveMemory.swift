import CryptoKit
import Foundation

/// Closed vocabulary shared by the writer and reader. In particular there is
/// no field for free text, executable arguments, coordinates or AX references.
package struct SkydiveMemory: Codable, Sendable {
    package enum Role: String, Codable, CaseIterable, Sendable {
        case application, window, dialog, sheet, group, toolbar, splitgroup, region, navigation
        case button, link, checkbox, radio, radiobutton, slider
        case switcher = "switch"
        case menubutton
        case menu, menuitem, tab, tabgroup, image, webarea, canvas, scrollarea, list, outline
        case row, cell, table, text, statictext, heading, textarea, textfield, searchfield, combobox, editor
    }

    package enum Tool: String, Codable, Sendable {
        case click = "desktop_click"
        case check = "desktop_check"
        case doubleClick = "desktop_double_click"
        case mouseClick = "desktop_mouse_click"
        case press = "desktop_press"
        case focus = "desktop_focus"
        case hotkey = "desktop_hotkey"
        case key = "desktop_key"
        case type = "desktop_type"
        case scrollTo = "desktop_scroll_to"
        case setValue = "desktop_set_value"
    }

    package struct Surface: Codable, Hashable, Sendable {
        package let app: UInt64
        package let build: UInt64
        package let focus: Role
        package let nearby: [Role]

        package init(app: UInt64, build: UInt64, focus: Role, nearby: [Role]) {
            self.app = app
            self.build = build
            self.focus = focus
            self.nearby = nearby
        }
    }

    package struct Step: Codable, Hashable, Sendable {
        package enum Evidence: String, Codable, Sendable { case focused, appeared, inputObserved }
        package let tool: Tool
        package let target: Role
        package let evidence: Evidence
        package let effect: Role

        package init(tool: Tool, target: Role, evidence: Evidence, effect: Role) {
            self.tool = tool
            self.target = target
            self.evidence = evidence
            self.effect = effect
        }
    }

    package struct Route: Codable, Hashable, Sendable {
        package let surface: Surface
        package let steps: [Step]
        package var support: Int
        package var day: Int

        package init(surface: Surface, steps: [Step], support: Int, day: Int) {
            self.surface = surface
            self.steps = steps
            self.support = support
            self.day = day
        }
    }

    package struct Transition: Codable, Hashable, Sendable {
        package let surface: Surface
        package let tool: Tool
        package let target: Role
        package let next: Role

        package init(surface: Surface, tool: Tool, target: Role, next: Role) {
            self.surface = surface
            self.tool = tool
            self.target = target
            self.next = next
        }
    }

    /// Aggregate readiness in 20 ms buckets, never individual measurements.
    package struct Timing: Codable, Sendable {
        package let transition: Transition
        package let ticks: Int
        package let repeated: Bool
        package let day: Int

        package init(transition: Transition, ticks: Int, repeated: Bool, day: Int) {
            self.transition = transition
            self.ticks = ticks
            self.repeated = repeated
            self.day = day
        }
    }

    package static let maximumBytes = 64 * 1024
    package static let maximumRoutes = 48
    package static let maximumTimings = 32
    private var schema = 1
    package let salt: UUID
    package var routes = [Route]()
    // Omitting this field preserves the canonical bytes of pre-timing archives.
    package var timings: [Timing]?

    package init() {
        salt = UUID()
    }

    /// Compare local bundle metadata with archived surfaces without storing the original strings.
    package func digest(_ value: String) -> UInt64 {
        var hash = SHA256()
        withUnsafeBytes(of: salt.uuid) { hash.update(bufferPointer: $0) }
        hash.update(data: Data(value.utf8))
        return hash.finalize().prefix(8).reduce(0) { ($0 << 8) | UInt64($1) }
    }

    package func encoded() throws -> Data {
        let entries = timings ?? []
        guard schema == 1, routes.count <= Self.maximumRoutes,
            entries.count <= Self.maximumTimings, Set(entries.map(\.transition)).count == entries.count,
            entries.allSatisfy({
                (1...100).contains($0.ticks) && (0...1_000_000).contains($0.day)
                    && $0.transition.surface.nearby.count <= 10
            }),
            routes.allSatisfy({
                (1...3).contains($0.steps.count) && (1...8).contains($0.support)
                    && (0...1_000_000).contains($0.day) && $0.surface.nearby.count <= 10
            })
        else { throw CocoaError(.fileReadCorruptFile) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let bytes = try encoder.encode(self)
        guard bytes.count <= Self.maximumBytes else { throw CocoaError(.fileReadTooLarge) }
        return bytes
    }

    package static func decode(_ bytes: Data) throws -> Self {
        guard !bytes.isEmpty, bytes.count <= maximumBytes else { throw CocoaError(.fileReadCorruptFile) }
        let memory = try JSONDecoder().decode(Self.self, from: bytes)
        // Also reject unknown keys instead of persisting any unvalidated payload.
        guard try memory.encoded() == bytes else { throw CocoaError(.fileReadCorruptFile) }
        return memory
    }
}
