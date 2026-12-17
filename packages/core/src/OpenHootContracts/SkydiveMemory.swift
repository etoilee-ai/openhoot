import Foundation

/// Closed vocabulary shared by the writer and reader. In particular there is
/// no field for free text, executable arguments, coordinates or AX references.
package struct SkydiveMemory: Codable, Sendable {
    package enum Role: String, Codable, Sendable {
        case application, window, dialog, sheet, group, toolbar, splitgroup, region, navigation
        case button, link, checkbox, radio, radiobutton, slider
        case switcher = "switch"
        case menubutton
        case menu, menuitem, tab, tabgroup, image, webarea, canvas, scrollarea, list, outline
        case row, cell, table, text, statictext, heading, textarea, textfield, searchfield, combobox, editor
    }

    package enum Tool: String, Codable, Sendable {
        case click = "desktop_click"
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

    package static let maximumBytes = 64 * 1024
    package static let maximumRoutes = 48
    private var schema = 1
    package let salt: UUID
    package var routes = [Route]()

    package init() {
        salt = UUID()
    }

    package func encoded() throws -> Data {
        guard schema == 1, routes.count <= Self.maximumRoutes,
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
