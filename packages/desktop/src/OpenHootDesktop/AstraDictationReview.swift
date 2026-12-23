import Foundation
import OpenHootContracts
import OpenHootInterface
import Synchronization

/// Holds one explicitly opted-in microphone recording. The helper has no cloud
/// client. The desktop starts a review only after verifying the original paste.
@MainActor
package final class AstraDictationReview {
    package static let maximumSeconds = 60
    private static let maximumBytes = maximumSeconds * 16_000 * 2
    typealias Result = DictationTranscript.AstraReview
    typealias Request = @MainActor (Data, String) async -> Result

    struct Session {
        let request: Request
        let cancel: @MainActor () -> Void
        var submitted: @MainActor () -> Bool = { false }
    }

    // The process writes on a background queue. The check can outlive the
    // process, but must never retain its request, recording or transcript.
    private final class Submission: Sendable {
        let written = Mutex(false)
    }

    private let enabled: @MainActor () -> Bool
    private let prepare: @MainActor () -> Session
    private var session: Session?
    private var id: String?
    private var audio = Data()
    private var sealed = false
    private var overLimit = false
    private var pending: Task<Result, Never>?
    private var generation = UUID()

    package convenience init() {
        self.init(
            enabled: { UserDefaults.standard.bool(forKey: AppPreferences.astraDictationReviewKey) },
            prepare: {
                let submission = Submission()
                let reviewer = AstraWordReviewer { event in
                    if event == "turn" { submission.written.withLock { $0 = true } }
                }
                reviewer.prepare()
                return Session(
                    request: reviewer.review, cancel: reviewer.cancel,
                    submitted: { submission.written.withLock { $0 } })
            })
    }

    init(enabled: @escaping @MainActor () -> Bool, prepare: @escaping @MainActor () -> Session) {
        self.enabled = enabled
        self.prepare = prepare
    }

    package func begin(id: String) {
        cancel()
        guard !id.isEmpty, enabled() else { return }
        self.id = id
    }

    package func append(_ pcm: Data, id: String) {
        guard self.id == id, !overLimit else { return }
        guard !sealed, pcm.count.isMultiple(of: 2), enabled() else { return cancel() }
        guard !pcm.isEmpty else { return }
        guard pcm.count <= Self.maximumBytes - audio.count else {
            releaseRecording()
            overLimit = true
            return
        }
        // Preparation has no access to audio or text. Never reuse a thread across recordings.
        if session == nil { session = prepare() }
        audio.append(pcm)
    }

    package func seal(id: String) {
        guard self.id == id else { return }
        sealed = true
    }

    package func tooLong(id: String) -> Bool { self.id == id && overLimit }

    package func submissionCheck(id: String) -> @MainActor () -> Bool {
        guard self.id == id, let session else { return { false } }
        return session.submitted
    }

    package func cancel(id: String) {
        if self.id == id { cancel() }
    }

    private func releaseRecording() {
        session?.cancel()
        session = nil
        audio = Data()
    }

    package func cancel() {
        generation = UUID()
        pending?.cancel()
        pending = nil
        id = nil
        releaseRecording()
        sealed = false
        overLimit = false
    }

    package func finish(
        id: String, text: String, risk: DictationRisk?, transcript: String?
    ) async -> DictationTranscript.AstraReview {
        guard id == self.id, pending == nil else { return .init(failure: .unavailable) }
        let token = generation
        defer { if generation == token { cancel() } }
        guard !overLimit else { return .init(failure: .tooLong) }
        guard let risk, risk.score.isFinite, (0...1).contains(risk.score) else { return .init(failure: .unscored) }
        guard risk.shouldReview else { return .init(edits: []) }
        guard sealed, !audio.isEmpty, let session, enabled(), !Task.isCancelled else {
            return .init(failure: .unavailable)
        }
        guard let transcript, !transcript.isEmpty, !text.isEmpty, text.utf8.count <= 4096,
            transcript.utf8.count <= 4096,
            transcript.filter({ !$0.isWhitespace }).utf8.elementsEqual(text.filter { !$0.isWhitespace }.utf8)
        else { return .init(failure: .invalid) }
        let work = Task { [audio, enabled] in
            guard enabled(), !Task.isCancelled else { return Result(failure: .unavailable) }
            return await session.request(audio, transcript)
        }
        pending = work
        audio = Data()
        let result = await withTaskCancellationHandler {
            await work.value
        } onCancel: {
            work.cancel()
        }
        guard generation == token, enabled(), !Task.isCancelled, !work.isCancelled else {
            return .init(failure: .unavailable)
        }
        guard result.failure == nil, !result.edits.isEmpty else { return result }
        guard result.edits.count <= Result.maximumEdits else {
            return .init(failure: .invalid, returnedCount: result.returnedCount)
        }
        let edits = result.edits.compactMap { edit -> Result.Edit? in
            guard let original = Self.deliveredSpan(edit.original, in: transcript, delivered: text),
                original != edit.replacement
            else { return nil }
            return .init(original: original, replacement: edit.replacement)
        }
        guard !edits.isEmpty else { return .init(failure: .invalid, returnedCount: result.returnedCount) }
        return .init(edits: edits, returnedCount: result.returnedCount)
    }

    /// The reply quotes raw ASR. Translate a unique literal span across whitespace
    /// changes only. Never guess which occurrence to replace.
    private static func deliveredSpan(_ original: String, in raw: String, delivered: String) -> String? {
        guard !original.isEmpty, original.first?.isWhitespace == false, original.last?.isWhitespace == false,
            let range = raw.range(of: original, options: .literal),
            range == raw.range(of: original, options: [.literal, .backwards])
        else { return nil }
        let start = raw[..<range.lowerBound].filter { !$0.isWhitespace }.count
        let length = original.filter { !$0.isWhitespace }.count
        let indices = delivered.indices.filter { !delivered[$0].isWhitespace }
        guard length > 0, start + length <= indices.count else { return nil }
        let target = indices[start]..<delivered.index(after: indices[start + length - 1])
        let quoted = String(delivered[target])
        guard delivered.range(of: quoted, options: .literal) == target,
            delivered.range(of: quoted, options: [.literal, .backwards]) == target
        else { return nil }
        return quoted
    }
}
