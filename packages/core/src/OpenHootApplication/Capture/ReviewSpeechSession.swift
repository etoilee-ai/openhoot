import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootPorts

/// One card on the desktop island waiting for the person's spoken reply: a Computer Use
/// confirmation or a task's question. Live tokens come from its owner's capture. Between captures
/// only a microphone utterance is transcribed, without running task detection.
/// The card displays words from the local speech model as they arrive. The selected intent
/// model judges replies against the card in the order they were heard.
@MainActor
package final class ReviewSpeechSession {
    /// The longest reply heard as one utterance. An open answer to a question takes longer than
    /// "confirm"; a clip this long still fits the core's 1 MiB message as base64.
    package nonisolated static let maximumUtteranceMS: Double = 20_000
    /// The most UTF-8 bytes of one reply's words.
    package nonisolated static let maximumTextBytes = 1024
    package typealias Transcribe = @MainActor (Data) async throws -> [SpeechToken]
    package typealias OpenTranscription = @MainActor () async throws -> ReplyTranscription
    private nonisolated static let maximumBytes = Int(maximumUtteranceMS / 1000) * 32_000
    let owner: UUID
    let id: UUID
    let captureStartMS: Double?
    private let card: ReviewSpeechCard
    private let judge: SpokenReplyJudge
    private let transcribe: Transcribe?
    private let openTranscription: OpenTranscription?
    private let reply: @Sendable (CoreMessage) -> Void
    private var transcription: Task<Void, Never>?
    private var judging: Task<Void, Never>?
    private var words = Words()
    /// The idle utterance being spoken, heard as it comes.
    private var preview: Preview?
    /// The words of the reply being spoken last sent to the App.
    private var shown = (text: "", tentative: "")

    init(
        owner: UUID, id: UUID, card: ReviewSpeechCard, judge: SpokenReplyJudge,
        captureStartMS: Double?, discardOpenUtterance: Bool, transcribe: Transcribe?,
        openTranscription: OpenTranscription? = nil,
        reply: @escaping @Sendable (CoreMessage) -> Void
    ) {
        self.transcribe = transcribe
        self.openTranscription = openTranscription
        self.owner = owner
        self.id = id
        self.card = card
        self.judge = judge
        self.captureStartMS = captureStartMS
        self.reply = reply
        words.invalid = discardOpenUtterance
    }

    func live(_ tokens: [SpeechToken], capturedMS: Double) {
        guard let captureStartMS else { return }
        // A batch's tokens that are not final are the provider's whole current guess.
        let tentative = tokens.filter {
            !$0.isFinal && ($0.startMS ?? captureStartMS) >= captureStartMS
        }
        .map(\.text).joined()
        for token in tokens where token.isFinal {
            if token.isEndpoint {
                let eligible =
                    token.utteranceRangeMS.map {
                        $0.lowerBound >= captureStartMS
                            && $0.upperBound - $0.lowerBound <= Self.maximumUtteranceMS
                    } ?? true
                if eligible, let text = words.complete, let end = words.endMS,
                    (0...Self.maximumUtteranceMS).contains(capturedMS - end)
                {
                    heard(text)
                }
                words = Words()
                shown = ("", "")
            } else {
                words.append(token, after: captureStartMS)
            }
        }
        if !words.invalid { show(words.text, tentative) }
    }

    /// Audio of the idle utterance being spoken, `offset` bytes into it. Its words go back to the
    /// App as they come; audio out of order ends that until the next utterance.
    func audio(_ pcm: Data, offset: Int) {
        guard let openTranscription, captureStartMS == nil, transcription == nil else { return }
        if offset == 0 {
            preview?.cancel()
            shown = ("", "")
            preview = Preview(open: openTranscription) { [weak self] in self?.show($0, $1) }
        }
        guard let preview, preview.received == offset, !pcm.isEmpty, pcm.count.isMultiple(of: 2),
            offset + pcm.count <= Self.maximumBytes
        else {
            self.preview?.cancel()
            self.preview = nil
            return
        }
        preview.push(pcm)
    }

    /// The whole idle utterance once it ended. When the model heard all of it as it was spoken,
    /// its words are the reply; otherwise the clip is transcribed now.
    func clip(_ pcm: Data) {
        guard let transcribe, captureStartMS == nil, transcription == nil else { return }
        let preview = self.preview?.received == pcm.count ? self.preview : nil
        if preview == nil { endPreview() }
        guard !pcm.isEmpty, pcm.count <= Self.maximumBytes, pcm.count.isMultiple(of: 2) else {
            endPreview()
            reply(.reviewSpeechResult(id: id, text: nil))
            return
        }
        transcription = Task { [weak self] in
            do {
                try Task.checkCancellation()
                let tokens: [SpeechToken]
                if let preview {
                    tokens = try await preview.finish()
                } else {
                    tokens = try await transcribe(pcm)
                }
                guard let self, !Task.isCancelled else { return }
                var words = Words()
                for token in tokens where !token.isEndpoint { words.append(token, after: 0) }
                heard(words.complete ?? "")
            } catch {
                if let self, !Task.isCancelled {
                    reply(.reviewSpeechResult(id: id, text: nil, retryable: Self.canRetry(error)))
                }
            }
            if let self, self.preview === preview { self.preview = nil }
            self?.transcription = nil
        }
    }

    func stop(unavailable: Bool = false) {
        endPreview()
        transcription?.cancel()
        transcription = nil
        judging?.cancel()
        judging = nil
        judge.close()
        if unavailable { reply(.reviewSpeechResult(id: id, text: nil)) }
    }

    private func endPreview() {
        preview?.cancel()
        preview = nil
    }

    /// The words of the reply being spoken, when they changed.
    private func show(_ text: String, _ tentative: String) {
        guard text != shown.text || tentative != shown.tentative else { return }
        shown = (text, tentative)
        guard !text.isEmpty || !tentative.isEmpty else { return }
        reply(.reviewSpeechPartial(id: id, text: text, tentative: tentative))
    }

    /// Words with nothing in them answer nothing and are not judged. A model that cannot judge
    /// leaves the card to its buttons.
    private func heard(_ text: String) {
        shown = ("", "")
        reply(.reviewSpeechResult(id: id, text: text))
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let previous = judging
        judging = Task { [weak self, card, judge, id, reply] in
            await previous?.value
            guard !Task.isCancelled else { return }
            let decision = (try? await judge.judge(card, text)) ?? .unavailable
            guard !Task.isCancelled, self != nil else { return }
            reply(.reviewSpeechDecision(id: id, text: text, decision: decision))
        }
    }

    private static func canRetry(_ error: Error) -> Bool {
        if let error = error as? URLError {
            return [
                .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
                .cannotFindHost, .dnsLookupFailed, .resourceUnavailable,
            ].contains(error.code)
        }
        switch (error as? any CoreProblemCarrying)?.problem?.code {
        case "cloud.request_failed", "speech.recovery_failed", "speech.recovery_timeout": return true
        default: return false
        }
    }

    /// One idle utterance heard while it is spoken. Pushes run one after another; `finish` waits for
    /// them and returns the utterance's final tokens. Each task holds the preview until it ends, so
    /// a cancelled one still closes the model's session.
    @MainActor private final class Preview {
        private(set) var received = 0
        private let show: (String, String) -> Void
        private var transcription: ReplyTranscription?
        private var work: Task<Void, Never>?
        private var failure: Error?
        private var finals: [SpeechToken] = []
        private var ended = false

        init(open: @escaping OpenTranscription, show: @escaping (String, String) -> Void) {
            self.show = show
            work = Task { [self] in
                do {
                    let opened = try await open()
                    if ended { await opened.cancel() } else { transcription = opened }
                } catch { failure = error }
            }
        }

        func push(_ pcm: Data) {
            received += pcm.count
            let previous = work
            work = Task { [self] in
                await previous?.value
                guard !ended, failure == nil, let transcription else { return }
                do {
                    let tokens = try await transcription.push(pcm)
                    if !ended { take(tokens) }
                } catch { failure = error }
            }
        }

        func finish() async throws -> [SpeechToken] {
            await work?.value
            if let failure {
                // A failed push leaves the model's session open, and nothing else can end it now.
                cancel()
                throw failure
            }
            guard !ended, let transcription else { throw CancellationError() }
            ended = true
            let tokens = try await transcription.finish()
            return finals + tokens.filter { $0.isFinal }
        }

        func cancel() {
            guard !ended else { return }
            ended = true
            let previous = work
            Task { [self] in
                await previous?.value
                await transcription?.cancel()
            }
        }

        private func take(_ tokens: [SpeechToken]) {
            var tentative: String?
            for token in tokens where !token.isEndpoint {
                if token.isFinal {
                    finals.append(token)
                    tentative = ""
                } else {
                    tentative = token.text
                }
            }
            guard let tentative else { return }
            show(finals.map(\.text).joined(), tentative)
        }
    }

    /// Keep the entire utterance together. Dropping an invalid prefix could turn a refusal into
    /// an approval. Only an utterance endpoint (or the end of an idle clip) completes the words.
    private struct Words {
        var text = ""
        var speaker: String?
        var startMS: Double?
        var endMS: Double?
        var invalid = false
        var complete: String? { invalid || text.isEmpty ? nil : text }

        mutating func append(_ token: SpeechToken, after minimum: Double) {
            guard !invalid, !token.text.isEmpty else { return }
            guard token.isFinal, let start = token.startMS, let end = token.endMS,
                start.isFinite, end.isFinite, start >= minimum, end >= start,
                start >= (startMS ?? start), end >= (endMS ?? end),
                end - (startMS ?? start) <= ReviewSpeechSession.maximumUtteranceMS,
                speaker == nil || token.speaker == nil || speaker == token.speaker,
                text.utf8.count + token.text.utf8.count <= ReviewSpeechSession.maximumTextBytes
            else {
                invalid = true
                return
            }
            startMS = startMS ?? start
            endMS = end
            speaker = speaker ?? token.speaker
            text += token.text
        }
    }
}
