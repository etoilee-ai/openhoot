import Foundation
import OpenHootConfiguration
import OpenHootContracts

/// Task directories for relative links and the sheet's "open folder" button.
package enum TaskFolder {
    /// Matches Agents.prepare; result text must never change the base of relative links.
    package static func workingDirectory(for task: TaskSnapshot, home: URL? = nil) -> URL? {
        let work = taskDirectory(for: task, home: home).appendingPathComponent("work")
        return isDirectory(work) ? work : nil
    }

    /// The path the result names, else the contract's `<home>/tasks/<id>/repo` or `/work`; nil unless it exists.
    package static func url(for task: TaskSnapshot, home: URL? = nil) -> URL? {
        let files = FileManager.default
        let pathInText = /\/[^\s`"'（）()<>]*\/tasks\/[A-Za-z0-9_-]+(?:\/[^\s`"'（）()<>]*)?/
        if let detail = task.detail, let match = detail.firstMatch(of: pathInText) {
            var url = URL(fileURLWithPath: String(match.output))
            while url.path.contains("/tasks/") {
                var isDirectory: ObjCBool = false
                if files.fileExists(atPath: url.path, isDirectory: &isDirectory) {
                    return isDirectory.boolValue ? url : url.deletingLastPathComponent()
                }
                url.deleteLastPathComponent()
            }
        }
        let base = taskDirectory(for: task, home: home)
        return ["repo", "work"].map { base.appendingPathComponent($0) }.first(where: isDirectory)
    }

    private static func taskDirectory(for task: TaskSnapshot, home: URL?) -> URL {
        let home =
            home ?? ProcessInfo.processInfo.environment["OPENHOOT_HOME"]
            .map {
                URL(fileURLWithPath: $0)
            }
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".openhoot")
        return home.appendingPathComponent("tasks").appendingPathComponent(task.id)
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }
}
