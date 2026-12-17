import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

/// Only the open utterance and the last few observations belong to a microphone capture.
/// A pause, mute or cancellation never promotes a provisional transcript to an instruction.
struct VoiceCapture {
    enum Commit {
        case words(String)
        case tooLong
    }
    private var confirmed = ""
    private var draft = ""
    private var overflow = false
    private var held = false
    private var atEndpoint = false
    private var active = false
    private var frames: [VoiceInput.Frame] = []
    private var sequence = 0
    private var projection = SpeechProjection()
    private var latestPartial: Double?
    private var ignoring = false

    mutating func discardUtterance() {
        ignoring = speaking
        confirmed = ""
        draft = ""
        latestPartial = nil
        overflow = false
        projection = SpeechProjection()
    }

    mutating func preview(through endMS: Double?, cadence: SpeechProjection.Cadence) -> String? {
        guard let endMS, latestPartial == endMS, !held, !ignoring, !overflow, !draft.isEmpty,
            confirmed.utf8.count + draft.utf8.count <= AppMessage.maximumSteerBytes
        else { return nil }
        return projection.observe(confirmed + draft, through: endMS, cadence: cadence)
    }

    /// After an incompatible hypothesis, even a return to the former text
    /// requires two fresh observations. The unconfirmed text stays visible.
    mutating func withdrawProjection() { projection = SpeechProjection() }

    var extendsProjection: Bool {
        !held && !ignoring && !overflow && !draft.isEmpty && projection.matches(confirmed + draft)
    }

    var speaking: Bool { active || !confirmed.isEmpty || !draft.isEmpty || overflow }
    var transcript: DictationTranscript {
        DictationTranscript(text: confirmed, unconfirmed: draft)
    }

    mutating func activity(_ value: Bool) { active = value }

    mutating func hold(_ value: Bool) -> Commit? {
        held = value
        if held { projection = SpeechProjection() }
        return !value && atEndpoint && !active ? commit() : nil
    }

    /// Endpoint markers can occur more than once in a provider packet. Never infer an
    /// endpoint from punctuation, the language or the meaning of the words.
    mutating func accept(_ token: SpeechToken) -> Commit? {
        if ignoring {
            if token.isEndpoint {
                ignoring = false
                active = false
                atEndpoint = false
            }
            return nil
        }
        if token.isEndpoint {
            active = false
            latestPartial = nil
            draft = ""
            atEndpoint = true
            return held ? nil : commit()
        }
        if !token.isFinal, let end = token.endMS {
            guard end.isFinite, end >= 0, end > (latestPartial ?? -1) else { return nil }
            latestPartial = end
        }
        if atEndpoint && !confirmed.isEmpty && !overflow { confirmed += "\n" }
        atEndpoint = false
        if token.isFinal {
            draft = ""
            if confirmed.utf8.count + token.text.utf8.count > AppMessage.maximumSteerBytes {
                overflow = true
            } else if !overflow {
                confirmed += token.text
            }
        } else {
            draft = String(token.text.prefix(4096))
        }
        return nil
    }

    /// Some recognizers close cleanly without emitting a final boundary.
    /// Tentative text is never copied into confirmed text, even on explicit Done.
    mutating func finish() -> Commit? {
        active = false
        guard !ignoring, overflow || !confirmed.isEmpty else { return nil }
        return commit()
    }

    private mutating func commit() -> Commit {
        defer {
            atEndpoint = false
            projection = SpeechProjection()
            confirmed = ""
            draft = ""
            overflow = false
        }
        // An oversized message is rejected in full, even if it spans several held endpoints.
        return overflow ? .tooLong : .words(confirmed)
    }

    /// Reject delayed frames, including frames that arrive after a newer privacy clear.
    /// An unreadable or changed foreground window invalidates the whole previous sequence.
    @discardableResult
    mutating func observe(
        sequence next: Int, capturedAt: Double, screen: TaskScreen?, image: Data?, now: Double = nowMS()
    ) -> Bool {
        guard next > sequence else { return false }
        sequence = next
        guard var screen, screen.image == nil, AppMessage.validSteerImage(image),
            (-100...4_000).contains(now - capturedAt), capturedAt >= (frames.last?.capturedAt ?? 0),
            screen.app.utf8.count <= 1024, (screen.bundleID?.utf8.count ?? 0) <= 1024,
            (screen.window?.utf8.count ?? 0) <= 4096, (screen.focused?.utf8.count ?? 0) <= 8192
        else {
            frames.removeAll()
            return true
        }
        if let view = screen.liveView,
            image == nil || UUID(uuidString: view.id) == nil || !(1...1024).contains(view.width)
                || !(1...1024).contains(view.height)
        {
            screen.liveView = nil
        }
        screen.selection = screen.selection.map { String($0.prefix(TaskScreen.selectionLimit)) }
        var changed = false
        if let previous = frames.last {
            if previous.screen.app != screen.app || previous.screen.bundleID != screen.bundleID
                || previous.screen.window != screen.window || (previous.image != nil && image == nil)
            {
                frames.removeAll()
                changed = true
            } else if previous.image == image {
                frames.removeLast()
            }
        }
        frames.append(.init(capturedAt: capturedAt, screen: screen, image: image))
        frames = Array(frames.suffix(3))
        return changed
    }

    mutating func recent(now: Double = nowMS()) -> [VoiceInput.Frame] {
        frames.removeAll { !(-100...4_000).contains(now - $0.capturedAt) }
        return frames
    }
}
