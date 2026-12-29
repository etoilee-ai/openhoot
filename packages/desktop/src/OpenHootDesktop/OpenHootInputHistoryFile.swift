import Foundation

/// Where dictation keeps its records: a JSON file each for History, the daily numbers and the
/// dictionary in OPENHOOT_HOME, readable only by this user, never uploaded or synced (owner 2026-12-02).
package struct OpenHootInputHistoryFile: Sendable {
    package enum Name: String, Sendable { case history, usage, dictionary }

    package let url: URL
    private let name: Name

    package init(home: URL, name: Name = .history) {
        self.name = name
        url = home.appendingPathComponent("openhoot-input", isDirectory: true)
            .appendingPathComponent("\(name.rawValue).json")
    }

    /// The saved file, or nil before the first dictation.
    package func read() throws -> Data? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Data(contentsOf: url)
    }

    package func write(_ data: Data) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: [.atomic])
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Moves a file that can't be read out of the way, so the next save never overwrites it.
    package func setAside(at now: Date = Date()) throws {
        let stamp = Int(now.timeIntervalSince1970)
        try FileManager.default.moveItem(
            at: url,
            to: url.deletingLastPathComponent().appendingPathComponent(
                "\(name.rawValue).unreadable-\(stamp).json"))
    }
}
