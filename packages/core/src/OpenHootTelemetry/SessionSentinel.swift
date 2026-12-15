import Foundation

/// App-owned marker of the running session (`<home>/logs/session.json`). It is rewritten when the
/// session state changes and removed on a clean quit, so a file left behind at the next launch means
/// the previous App did not exit cleanly (crash, force quit or power loss).
package final class SessionSentinel {
    package struct Session: Codable, Equatable {
        package var appSessionID: String
        package var version: String?
        package var startedAt: Double
        package var updatedAt: Double
        package var state: String
    }

    private let file: URL
    private let now: () -> Date
    private var current: Session?

    package init(home: URL, now: @escaping () -> Date = Date.init) {
        file = home.appendingPathComponent("logs/session.json")
        self.now = now
    }

    /// Starts this session and returns the previous one if it never ended cleanly.
    package func begin(appSessionID: String, version: String?) -> Session? {
        let previous = (try? Data(contentsOf: file)).flatMap {
            try? JSONDecoder().decode(Session.self, from: $0)
        }
        let at = now().timeIntervalSince1970 * 1000
        current = Session(
            appSessionID: appSessionID, version: version, startedAt: at, updatedAt: at,
            state: "idle")
        save()
        return previous
    }

    package func update(state: String) {
        guard var session = current, session.state != state else { return }
        session.state = state
        session.updatedAt = now().timeIntervalSince1970 * 1000
        current = session
        save()
    }

    package func end() {
        current = nil
        try? FileManager.default.removeItem(at: file)
    }

    private func save() {
        guard let current, let data = try? JSONEncoder().encode(current) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try? data.write(to: file, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }
}
