/// What was in front on the Mac when a spoken task started, read by the App through Accessibility when
/// tasks get OpenHoot Computer Use. The agent sees it as
/// untrusted context next to the request, with a picture of the window when available.
package struct TaskScreen: Codable, Equatable, Sendable {
    package var app: String
    package var bundleID: String?
    package var window: String?
    /// The focused element as OpenHoot Computer Use describes it, such as `text_field "Message"`.
    package var focused: String?
    package var selection: String?
    // Older senders did not distinguish an exact-limit selection from a cut prefix.
    private let selectionTruncated: Bool?
    package var selectionMayBeTruncated: Bool {
        guard let selection else { return false }
        return selectionTruncated ?? (selection.count >= Self.selectionLimit)
    }
    /// The picture of the window, a JPEG file the core saved with the task on this Mac. The App
    /// sends the picture itself next to this description (`capture.screen` `image`), never a path.
    package var image: String?

    /// A long selection stays readable next to the request; the agent can read the rest with
    /// `read_content`.
    package static let selectionLimit = 4_000

    package init(
        app: String, bundleID: String?, window: String?, focused: String?, selection: String?,
        image: String? = nil
    ) {
        self.app = app
        self.bundleID = bundleID
        self.window = window
        self.focused = focused
        let prefix = selection?.prefix(Self.selectionLimit)
        self.selection = prefix.map(String.init)
        if let selection, let prefix, prefix.count == Self.selectionLimit {
            selectionTruncated = prefix.endIndex != selection.endIndex
        } else {
            selectionTruncated = nil
        }
        self.image = image
    }

    /// Whether the focused element takes typed text, as the App marks it (`editable` among its
    /// states); nil when no focus is known, as in apps that draw their own interface.
    package var focusEditable: Bool? {
        focused.map { Self.words(of: $0).contains("editable") }
    }

    /// The bare words of an element description, its kind first and then its states, without the
    /// quoted label or value, which can be the person's text.
    package static func words(of description: String) -> [String] {
        description.replacing(/"(?:[^"\\]|\\.)*"/, with: " ")
            .split { !$0.isLetter && !$0.isNumber && $0 != "_" }.map(String.init)
    }

    /// The prompt section the agent reads.
    package var prompt: String {
        var lines = ["App: " + app + (bundleID.map { " (\($0))" } ?? "")]
        if let window { lines.append("Window: \(window)") }
        if let focused { lines.append("Focused: \(focused)") }
        if let selection {
            let cut =
                selectionMayBeTruncated ? " (cut; read_content reads all of it)" : ""
            lines.append("Selected text\(cut):\n\(selection)")
        }
        if image != nil { lines.append("A picture of this window as it looked is attached.") }
        return lines.joined(separator: "\n")
    }
}
