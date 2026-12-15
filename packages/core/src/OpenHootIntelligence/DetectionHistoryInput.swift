import Foundation
import OpenHootPorts
import OpenHootSupport

/// Size of the detector's JSON string array, including escaping, brackets and separators.
package struct DetectionHistoryInput {
    package static let maximumBytes = 512 * 1024
    package static let maximumCount = 4096

    // Advance these boundaries only when a request exceeds the history limits. The following requests
    // can append in the space left by that compaction without changing their shared prefix.
    private var discardedThrough = 0
    private var abbreviatedThrough = 0
    private var retainedPrefix: Set<Int> = []
    private var speechFloors: [Int: Int] = [:]

    private struct Message {
        let sequence: Int
        let text: String
        let bytes: Int

        init(_ frame: DetectionFrame, sequence: Int, encoder: JSONEncoder) throws {
            self.sequence = sequence
            text = try TaskDetector.encodeFrame(frame)
            // Charge every element one separator; the opening bracket accounts for the other byte.
            bytes = try encoder.encode(text).count + 1
        }
    }

    mutating func encode(
        _ frames: [DetectionFrame], maximumBytes: Int = Self.maximumBytes,
        maximumCount: Int = Self.maximumCount
    ) throws -> [String] {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.withoutEscapingSlashes]
        let from = frames.last?.judgeFrom ?? Int.max
        var plan = self
        var messages: [Message?] = try frames.enumerated().map { index, original in
            let id = original.judgeFrom == nil ? (original.sequence ?? index + 1) : Int.max
            var frame = original
            if index != frames.count - 1, id <= discardedThrough, !retainedPrefix.contains(id) {
                // A backlog can reveal speech older than the boundary for the first time.
                guard let last = frame.speech?.last, last.n >= from else { return nil }
                plan.retainedPrefix.insert(id)
            }
            if let floor = speechFloors[id], let speech = frame.speech {
                frame.speech = speech.filter { $0.n >= floor }
            }
            if id <= abbreviatedThrough { frame.toolResult = frame.toolResult?.abbreviated }
            return try Message(frame, sequence: id, encoder: encoder)
        }
        var bytes = messages.reduce(1) { $0 + ($1?.bytes ?? 0) }
        var count = messages.compactMap { $0 }.count
        let byteTarget = bytes > maximumBytes ? maximumBytes - maximumBytes / 4 : maximumBytes
        let countTarget = count > maximumCount ? maximumCount - maximumCount / 4 : maximumCount

        if bytes > maximumBytes {
            for (index, frame) in frames.enumerated() {
                guard let result = frame.toolResult, let original = messages[index],
                    original.sequence > abbreviatedThrough,
                    result.detail?.count ?? 0 > TaskContext.resultNoteLimit
                else { continue }
                var compact = frame
                compact.toolResult = result.abbreviated
                let replacement = try Message(compact, sequence: original.sequence, encoder: encoder)
                messages[index] = replacement
                plan.abbreviatedThrough = original.sequence
                bytes += replacement.bytes - original.bytes
                if bytes <= byteTarget { break }
            }
        }
        if bytes > byteTarget || count > countTarget, frames.last?.judgeFrom != nil {
            var latestIdentity: [String: Int] = [:]
            var latestResult: [String: Int] = [:]
            var required = Set([frames.count - 1])
            for (index, frame) in frames.enumerated() {
                if let row = frame.taskCall ?? frame.taskState {
                    latestIdentity[row.id] = index
                    latestResult.removeValue(forKey: row.id)
                }
                if let result = frame.toolResult { latestResult[result.id] = index }
                if let last = frame.speech?.last, last.n >= from { required.insert(index) }
            }
            required.formUnion(latestIdentity.values)
            required.formUnion(latestResult.values)
            for index in frames.indices where !required.contains(index) {
                guard let message = messages[index] else { continue }
                messages[index] = nil
                plan.discardedThrough = max(plan.discardedThrough, message.sequence)
                bytes -= message.bytes
                count -= 1
                if bytes <= byteTarget, count <= countTarget { break }
            }
            plan.retainedPrefix = Set(
                messages.compactMap { message in
                    guard let id = message?.sequence, id <= plan.discardedThrough else { return nil }
                    return id
                })
            // One speech event can contain both already judged sentences and a new backlog window.
            if bytes > maximumBytes {
                for index in required.sorted() {
                    guard let previous = messages[index], let speech = frames[index].speech,
                        let first = speech.first, first.n < from
                    else { continue }
                    var frame = frames[index]
                    frame.speech = speech.filter { $0.n >= from }
                    let replacement = try Message(frame, sequence: previous.sequence, encoder: encoder)
                    messages[index] = replacement
                    plan.speechFloors[previous.sequence] = from
                    bytes += replacement.bytes - previous.bytes
                    if bytes <= maximumBytes { break }
                }
            }
            plan.speechFloors = plan.speechFloors.filter { id, _ in
                id > plan.discardedThrough || plan.retainedPrefix.contains(id)
            }
        }
        guard bytes <= maximumBytes, count <= maximumCount else {
            throw CoreFailure("The new speech and its current task states exceed the model input limit.")
        }
        self = plan
        return messages.compactMap { $0?.text }
    }
}
