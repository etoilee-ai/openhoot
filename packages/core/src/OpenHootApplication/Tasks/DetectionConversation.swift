import OpenHootDomain
import OpenHootPorts

/// Stable facts in the order the capture observed them. The mutable ASR tail and the set of
/// sentences to judge belong to an individual request, never to this history.
struct DetectionConversation {
    private(set) var frames: [DetectionFrame] = []
    private var known: [String: TaskContext] = [:]
    private var observed = 0

    private var nextSequence = 1

    private mutating func append(_ event: DetectionFrame) {
        var frame = event
        frame.sequence = nextSequence
        nextSequence += 1
        frames.append(frame)
    }

    mutating func hear(_ transcript: TranscriptAssembler, enabled: Bool) {
        let start = observed
        observed = transcript.sentences.count
        guard enabled, start < observed else { return }
        let speech = (start..<observed).map {
            DetectionFrame.Sentence(n: $0 + 1, speech: transcript.sentences[$0], at: transcript.sentenceTimes[$0])
        }
        append(.init(speech: speech))
    }

    mutating func synchronize(_ rows: [TaskContext], captureID: String, changed: TaskRecord? = nil) {
        let visible = Set(rows.map(\.id))
        let removed = Set(known.keys).subtracting(visible)
        if !removed.isEmpty {
            frames.removeAll { frame in
                let id = frame.answerID ?? frame.taskCall?.id ?? frame.taskState?.id ?? frame.toolResult?.id
                return id.map(removed.contains) == true
            }
            for id in removed { known.removeValue(forKey: id) }
        }
        for value in rows {
            let row = value.forDetection
            let previous = known[row.id]
            guard previous != row, previous?.withoutResultNote != row else { continue }
            known[row.id] = row
            var frame = DetectionFrame()
            if row.kind == "answer", let answer = row.resultSummary {
                guard row.meetingIDs?.contains(captureID) == true, previous?.resultSummary != answer else { continue }
                frame.answerID = row.id
                frame.assistant = answer
            } else if row.status == "running",
                previous?.revision != row.revision,
                row.meetingIDs?.contains(captureID) == true
            {
                frame.taskCall = row
            } else if let previous, previous.revision == row.revision,
                previous.status != row.status, ["done", "failed", "cancelled"].contains(row.status)
            {
                frame.toolResult = .init(row: row, detail: changed?.id == row.id ? changed?.detail : nil)
            } else {
                // Restored, cross-capture and waiting tasks describe observed state, not new calls.
                frame.taskState = row
            }
            append(frame)
        }
    }

    func history(through sentence: Int) -> [DetectionFrame] {
        var result: [DetectionFrame] = []
        for frame in frames {
            if let speech = frame.speech, let last = speech.last, last.n > sentence {
                let prefix = speech.prefix { $0.n <= sentence }
                if !prefix.isEmpty {
                    var visible = frame
                    visible.speech = Array(prefix)
                    result.append(visible)
                }
                continue
            }
            result.append(frame)
        }
        return result
    }
}
