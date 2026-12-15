import AppKit
import Foundation
import OpenHootContracts

/// Opens a task's agent conversation in the agent's own app from the core's `task.session.opened`
/// answer (#272): the core may already have opened it (Claude Desktop); otherwise the app that
/// handles the answer's link (Codex's `codex://threads/`), or else the agent's own resume command
/// in Terminal.
@MainActor
package enum AgentClientHandoff {
    package enum Outcome: Equatable {
        case opened
        /// The core's problem, or nil when nothing on this Mac could open it.
        case failed(CoreProblem?)
    }

    package static func open(
        _ handoff: TaskSessionHandoff, workspace: NSWorkspace = .shared,
        directory: URL = FileManager.default.temporaryDirectory,
        findTerminal: @MainActor (NSWorkspace) -> URL? = {
            $0.urlForApplication(withBundleIdentifier: "com.apple.Terminal")
        },
        openInTerminal: @MainActor (NSWorkspace, URL, URL) async -> Bool = { workspace, terminal, file in
            // Keep NSWorkspace on the main actor. The completion runs on a concurrent queue.
            return await withCheckedContinuation { continuation in
                workspace.open(
                    [file], withApplicationAt: terminal, configuration: NSWorkspace.OpenConfiguration()
                ) { @Sendable app, error in
                    continuation.resume(returning: app != nil && error == nil)
                }
            }
        }
    ) async -> Outcome {
        if let problem = handoff.problem { return .failed(problem) }
        if handoff.opened { return .opened }
        if let link = handoff.url.flatMap(URL.init(string:)),
            workspace.urlForApplication(toOpen: link) != nil, workspace.open(link)
        {
            return .opened
        }
        guard let command = handoff.command, !command.isEmpty, let terminal = findTerminal(workspace),
            let file = try? writeScript(command, cwd: handoff.cwd, taskID: handoff.taskID, directory: directory)
        else { return .failed(nil) }
        if await openInTerminal(workspace, terminal, file) { return .opened }
        try? FileManager.default.removeItem(at: file)
        return .failed(nil)
    }

    /// A `.command` file Terminal runs: the agent's resume command from the task's folder. Opening
    /// a file needs no Automation permission, unlike scripting Terminal.
    package static func writeScript(
        _ command: [String], cwd: String?, taskID: String, directory: URL
    ) throws -> URL {
        let folder = directory.appendingPathComponent("openhoot-continue", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = String(taskID.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        // Concurrent attempts must never overwrite or clean up one another's commands.
        let file = folder.appendingPathComponent("\(name.isEmpty ? "task" : name)-\(UUID()).command")
        do {
            try script(command, cwd: cwd, removing: file).write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    package nonisolated static func script(_ command: [String], cwd: String?, removing file: URL? = nil) -> String {
        var lines = ["#!/bin/sh"]
        // macOS can report a successful launch before Terminal reads the script.
        if let file { lines.append("/bin/rm -f \(quoted(file.path))") }
        // The agents find a conversation by its ID from any folder; the task's own folder only
        // keeps relative paths as the task saw them.
        if let cwd { lines.append("cd \(quoted(cwd)) 2>/dev/null") }
        lines.append("exec " + command.map(quoted).joined(separator: " "))
        return lines.joined(separator: "\n") + "\n"
    }

    package nonisolated static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
