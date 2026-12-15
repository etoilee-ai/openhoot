import AppKit
import Foundation
import Observation
import OpenHootContracts

/// Where an agent's own tools were left on this Mac, for choosing a subscription in onboarding and
/// on Home (docs/design/desktop/onboarding.md). Only looked at: OpenHoot opens none of them and reads
/// no sign-in from an app.
package struct AgentTraces: Equatable, Sendable {
    /// The command-line tool's own folder, as the row names it: `~/.claude` or `~/.codex`.
    package var folder: String?
    /// The desktop app that signs in with the same account: Claude.app; for Codex, ChatGPT.app or
    /// Codex.app.
    package var app: String?
    /// The latest time the folder changed or macOS saw the app opened.
    package var lastUsed: Date?

    package init(folder: String? = nil, app: String? = nil, lastUsed: Date? = nil) {
        self.folder = folder
        self.app = app
        self.lastUsed = lastUsed
    }
}

/// The agents' traces on this Mac, read off the main thread when asked.
@MainActor @Observable
package final class InstalledAgents {
    package private(set) var traces: [ExecutorsSnapshot.ID: AgentTraces] = [:]
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let application: @Sendable (String) -> URL?

    package init(
        home: URL = URL(fileURLWithPath: NSHomeDirectory()),
        application: @escaping @Sendable (String) -> URL? = {
            NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0)
        }
    ) {
        self.home = home
        self.application = application
    }

    /// Looks again; an app installed or a tool used since shows on the next read.
    package func refresh() {
        let home = home
        let application = application
        Task { [weak self] in
            let found = await Task.detached(priority: .userInitiated) {
                Self.read(home: home, application: application, lastUsed: Self.lastUsed)
            }.value
            self?.traces = found
        }
    }

    /// The bundles that sign in with each agent's account, most specific first.
    package nonisolated static let apps: [ExecutorsSnapshot.ID: [String]] = [
        .claude: ["com.anthropic.claudefordesktop"],
        .codex: ["com.openai.chat", "com.openai.codex"],
    ]

    package nonisolated static func folder(_ id: ExecutorsSnapshot.ID) -> String {
        id == .claude ? ".claude" : ".codex"
    }

    package nonisolated static func read(
        home: URL, application: (String) -> URL?, lastUsed: (URL) -> Date?
    ) -> [ExecutorsSnapshot.ID: AgentTraces] {
        var result: [ExecutorsSnapshot.ID: AgentTraces] = [:]
        for id in ExecutorsSnapshot.ID.allCases {
            var traces = AgentTraces()
            let folder = home.appendingPathComponent(Self.folder(id), isDirectory: true)
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: folder.path, isDirectory: &directory),
                directory.boolValue
            {
                traces.folder = "~/" + Self.folder(id)
                traces.lastUsed = lastUsed(folder)
            }
            if let app = apps[id]?.lazy.compactMap(application).first {
                traces.app = app.path
                if let used = lastUsed(app), used > traces.lastUsed ?? .distantPast {
                    traces.lastUsed = used
                }
            }
            if traces != AgentTraces() { result[id] = traces }
        }
        return result
    }

    /// When macOS last saw an app opened, or a folder last changed.
    package nonisolated static func lastUsed(_ url: URL) -> Date? {
        if url.pathExtension == "app",
            let used = NSMetadataItem(url: url)?.value(forAttribute: NSMetadataItemLastUsedDateKey)
                as? Date
        {
            return used
        }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
            .contentModificationDate
    }
}
