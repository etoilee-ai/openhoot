import Foundation
import OpenHootContracts
import OpenHootDomain
import OpenHootKit
import OpenHootModelLibrary
import OpenHootPorts
import OpenHootSupport

/// A capture pins its installed model until it stops.
@MainActor
package final class LocalSpeech {
    let library: SpeechModelLibrary
    let provider: LocalTranscriptionProvider
    let polisher: LocalPolishProvider
    let transcriptionWarmup = ModelWarmup<LocalModelConfiguration?>(nil)
    let polishWarmup = ModelWarmup<LocalPolishProvider.Preference>(.disabled)

    package convenience init(home: URL) { self.init(library: SpeechModelLibrary(home: home)) }

    init(library: SpeechModelLibrary) {
        self.library = library
        provider = LocalTranscriptionProvider(library: library)
        polisher = LocalPolishProvider(library: library)
    }

    package func stream() throws -> any TranscriptionStream {
        let selection = try selected()
        guard let model = selection.model else { throw CoreFailure(Self.problem(ModelSelectionError(language: nil))) }
        return LocalSpeechStream(model: model, useMetal: selection.gpuAccelerationEnabled, provider: provider)
    }

    package func shutdown() async {
        transcriptionWarmup.cancel()
        polishWarmup.cancel()
        await polisher.shutdown()
        await provider.shutdown()
    }

    package func reviewTranscriber() throws -> (@MainActor (Data) async throws -> [SpeechToken])? {
        let selection = try selected()
        guard let model = selection.model else { return nil }
        return { [provider] pcm in
            let id = try await provider.start(model: model, useMetal: selection.gpuAccelerationEnabled, partials: false)
            do {
                var events = try await provider.push(pcm, to: id)
                events += try await provider.finish(id)
                return events.map(LocalSpeechStream.token).filter(\.isFinal)
            } catch {
                await provider.cancel(id)
                throw error
            }
        }
    }

    /// Opens a transcription that hears a reply while it is spoken, with words as they come.
    package func replyTranscription() throws -> (@MainActor () async throws -> ReplyTranscription)? {
        let selection = try selected()
        guard let model = selection.model else { return nil }
        return { [provider] in
            let id = try await provider.start(
                model: model, useMetal: selection.gpuAccelerationEnabled)
            return ReplyTranscription(
                push: { try await provider.push($0, to: id).map(LocalSpeechStream.token) },
                finish: { try await provider.finish(id).map(LocalSpeechStream.token) },
                cancel: { await provider.cancel(id) })
        }
    }

    func selected() throws -> SpeechModelLibrary.Selection {
        do {
            try library.registerPreviousInstallations()
            return try library.selection()
        } catch { throw CoreFailure(Self.problem(error)) }
    }

    static func problem(_ error: Error) -> CoreProblem {
        CoreProblem(
            "speech.local_failed", ["detail": error.localizedDescription],
            text: "本地转录失败：\(error.localizedDescription)")
    }
}

@MainActor
final class LocalSpeechStream: TranscriptionStream {
    var onTokens: ([SpeechToken]) -> Void = { _ in }
    var onFailure: (CaptureProblem) -> Void = { _ in }
    var onReady: () -> Void = {}

    private(set) var recognitionTime: Duration?
    private var scoreWords = false
    private var onReviewPrefix: ((String, Int) -> Void)?
    private var dictationVocabulary: (context: [String], saved: [String]) = ([], [])

    var acceptsLocalSavedVocabulary: Bool {
        useMetal && tracks != nil && !systemAudio && model.supportsSavedVocabulary
    }

    func setDictationVocabulary(_ terms: [String], savedVocabulary: [String]) {
        guard !closed, useMetal, tracks != nil, !systemAudio else { return }
        dictationVocabulary = (terms, savedVocabulary)
    }

    private var reviewWindows: [LocalRecognitionRisk]?

    func wordReviewRisk(for text: String) -> DictationRisk? {
        guard let reviewWindows, let profile = model.reviewProfile else { return nil }
        return DictationRisk(windows: reviewWindows, delivered: text, threshold: profile.threshold)
    }

    func requestWordRisk() {
        scoreWords = !systemAudio && useMetal && model.supportsAstraReview
    }

    func requestReviewPrefixes(_ receive: @escaping (String, Int) -> Void) {
        onReviewPrefix = receive
    }

    private var model: LocalSpeechModel
    private let fallback: LocalTranscriptionProvider.Fallback?
    private let tracks: TrackCapture?
    private var systemAudio: Bool { tracks?.systemAudio == true }
    private let useMetal: Bool
    private let provider: LocalTranscriptionProvider
    private let packets = AsyncStream<Data>.makeStream()
    private var worker: Task<Void, Never>?
    private var bufferedBytes = 0
    private var closed = false
    private var failure: CaptureProblem?
    private var hasConfirmedText = false
    private var minimumPauseMS = 0
    private var settledDraft: ((String) -> Void)?
    func observeSettledDraft(_ receive: @escaping (String) -> Void) { settledDraft = receive }

    init(
        model: LocalSpeechModel, useMetal: Bool, provider: LocalTranscriptionProvider,
        tracks: TrackCapture? = nil,
        fallback: LocalTranscriptionProvider.Fallback? = nil
    ) {
        self.fallback = fallback
        self.tracks = tracks
        self.model = model
        self.useMetal = useMetal
        self.provider = provider
    }

    var diagnostics: [String: Any] {
        ["provider": "local", "model": model.id, "bufferedBytes": bufferedBytes]
    }

    func requireEndpointPause(milliseconds: Int) { minimumPauseMS = milliseconds }

    func start() {
        guard worker == nil, !closed else { return }
        worker = Task {
            var session: UUID?
            do {
                let id: UUID
                if let tracks {
                    (id, model) = try await provider.startTracks(
                        model: model, useMetal: useMetal, capture: tracks,
                        fallback: fallback, scoreWords: scoreWords, earlyReview: onReviewPrefix != nil)
                } else {
                    id = try await provider.start(model: model, useMetal: useMetal, minimumPauseMS: minimumPauseMS)
                }
                session = id
                try Task.checkCancellation()
                onReady()
                for await pcm in packets.stream {
                    try Task.checkCancellation()
                    let batch = try await timed { try await self.provider.pushWithReview(pcm, to: id) }
                    bufferedBytes -= pcm.count
                    if !Task.isCancelled {
                        if !closed, let prefix = batch.prefix { onReviewPrefix?(prefix.text, prefix.endSample) }
                        deliver(batch.events)
                        if !closed, bufferedBytes == 0, let draft = batch.settledDraft {
                            settledDraft?(draft)
                        }
                    }
                }
                try Task.checkCancellation()
                let tail = try await timed {
                    // A stop can arrive before model verification selects the actual fallback.
                    let result = try await self.provider.finishWithReview(
                        id, vocabulary: self.model.supportsAstraReview ? self.dictationVocabulary.context : [],
                        savedVocabulary: self.acceptsLocalSavedVocabulary ? self.dictationVocabulary.saved : [])
                    self.reviewWindows = result.windows
                    return result.events
                }
                if !Task.isCancelled { deliver(tail) }
            } catch {
                if let session { await provider.cancel(session) }
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    private func timed<T>(_ work: @MainActor () async throws -> T) async rethrows -> T {
        let start = ContinuousClock.now
        defer { recognitionTime = (recognitionTime ?? .zero) + (ContinuousClock.now - start) }
        return try await work()
    }

    func push(_ data: Data) {
        guard !closed, !data.isEmpty else { return }
        // Bound RAM if model loading or decoding falls more than a minute behind the microphone.
        guard data.count <= 60 * 32_000 * (systemAudio ? 2 : 1) - bufferedBytes else {
            fail(CoreFailure("Local transcription fell behind the microphone. Choose a smaller model."))
            close()
            return
        }
        bufferedBytes += data.count
        packets.continuation.yield(data)
    }

    func stop() async -> CaptureProblem? {
        defer { dictationVocabulary = ([], []) }
        closed = true
        packets.continuation.finish()
        await worker?.value
        return failure
    }

    func close() {
        dictationVocabulary = ([], [])
        closed = true
        packets.continuation.finish()
        worker?.cancel()
    }

    func shutdown() async {
        close()
        await worker?.value
    }

    private func fail(_ error: Error) {
        guard failure == nil else { return }
        let incomplete = error as? IncompleteLocalTranscript
        if let incomplete { deliver(incomplete.segments) }
        let problem = CaptureProblem(
            active: LocalSpeech.problem(error), allowsPartialResult: incomplete != nil && hasConfirmedText)
        failure = problem
        onFailure(problem)
    }

    private func deliver(_ events: [LiveSegmentEvent]) {
        guard !events.isEmpty else { return }
        let tokens = events.map(Self.token)
        if tokens.contains(where: { $0.isFinal && !$0.isEndpoint && !$0.text.isEmpty }) { hasConfirmedText = true }
        guard tracks != nil else {
            for token in tokens { onTokens([token]) }
            return
        }
        // Apply settled turns and the whole replaceable draft in one update.
        onTokens(tokens)
    }

    nonisolated static func token(_ event: LiveSegmentEvent) -> SpeechToken {
        switch event {
        case .partial(let start, let text):
            SpeechToken(text: text, isFinal: false, startMS: Double(start) / 16)
        case .final(let samples, let text):
            SpeechToken(
                text: text, isFinal: true, startMS: Double(samples.lowerBound) / 16,
                endMS: Double(samples.upperBound) / 16)
        case .dictationParagraph(let samples, let source, let text, let isFinal):
            SpeechToken(
                text: text, isFinal: isFinal,
                speaker: source.map {
                    $0 == .microphone ? DictationSourceLabel.microphone : DictationSourceLabel.system
                },
                startMS: Double(samples.lowerBound) / 16,
                endMS: Double(samples.upperBound) / 16, isDictationParagraph: true)
        case .utteranceEnded(let samples):
            SpeechToken(
                text: "<end>", isFinal: true,
                utteranceRangeMS: (Double(samples.lowerBound) / 16)..<(Double(samples.upperBound) / 16))
        }
    }
}
