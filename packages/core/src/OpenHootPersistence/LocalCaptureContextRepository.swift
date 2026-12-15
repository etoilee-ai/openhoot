import Foundation
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

@MainActor
package final class LocalCaptureContextRepository: CaptureContextRepository {
    private let root: URL
    package init(home: URL) { root = home.appendingPathComponent("context") }

    private func directory(_ id: String) throws -> URL {
        guard UUID(uuidString: id) != nil else { throw CoreFailure("Invalid transcript context ID") }
        let current = root.appendingPathComponent("captures/\(id)")
        if FileManager.default.fileExists(atPath: current.path) { return current }
        // Read earlier task transcripts in place. New captures never create this directory.
        let previous = root.appendingPathComponent("meetings/\(id)")
        return FileManager.default.fileExists(atPath: previous.path) ? previous : current
    }
    private func write<T: Encodable>(_ value: T, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try encoder.encode(value).write(to: url, options: .atomic)
    }
    private func readable(_ url: URL) throws -> String {
        guard FileManager.default.isReadableFile(atPath: url.path) else {
            throw CoreFailure("Transcript context file is unavailable")
        }
        return url.path
    }
    package func saveTranscript(_ transcript: CaptureTranscript) throws {
        try write(
            transcript,
            to: directory(transcript.meetingID).appendingPathComponent("transcript.json"))
    }
    package func saveTasks(_ tasks: [TaskContext], meetingID: String) throws {
        try write(tasks, to: directory(meetingID).appendingPathComponent("tasks.json"))
    }
    func readTranscript(meetingID: String) throws -> (url: URL, value: CaptureTranscript) {
        let url = try directory(meetingID).appendingPathComponent("transcript.json")
        let transcript = try JSONDecoder().decode(
            CaptureTranscript.self, from: Data(contentsOf: url))
        guard transcript.meetingID == meetingID else {
            throw CoreFailure("Transcript context identity mismatch")
        }
        return (url, transcript)
    }
    package func transcriptPath(meetingID: String) throws -> String {
        try readable(readTranscript(meetingID: meetingID).url)
    }
    package func tasksPath(meetingID: String) throws -> String {
        try readable(directory(meetingID).appendingPathComponent("tasks.json"))
    }
    package func saveResult(_ text: String, taskID: String, revision: Int) throws -> String {
        let file = try resultURL(taskID: taskID, revision: revision)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        if FileManager.default.fileExists(atPath: file.path) {
            guard try String(contentsOf: file, encoding: .utf8) == text else {
                throw CoreFailure("Task result reference already contains a different result")
            }
        } else {
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
        return try readable(file)
    }
    package func resultPath(taskID: String, revision: Int) throws -> String {
        try readable(resultURL(taskID: taskID, revision: revision))
    }
    package func removeResults(taskID: String) throws {
        let url = try resultURL(taskID: taskID, revision: 1).deletingLastPathComponent()
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try FileManager.default.removeItem(at: url)
    }
    private func resultURL(taskID: String, revision: Int) throws -> URL {
        guard taskID.range(of: "^[A-Za-z0-9_-]+$", options: .regularExpression) != nil, revision > 0
        else {
            throw CoreFailure("Invalid task result reference")
        }
        return root.appendingPathComponent("results/\(taskID)/\(revision).md")
    }
}
