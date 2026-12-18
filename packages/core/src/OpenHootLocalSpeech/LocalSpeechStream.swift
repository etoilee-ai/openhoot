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

    private func skydiveSpeechConfiguration() throws -> LocalModelConfiguration {
        let selection = try library.selection()
        return LocalModelConfiguration(.skydiveTranscription, useGPU: selection.gpuAccelerationEnabled)
    }

    package func skydiveStream() throws -> any TranscriptionStream {
        let configuration = try skydiveSpeechConfiguration()
        return LocalSpeechStream(
            model: configuration.model, useMetal: configuration.useGPU, provider: provider, skydive: true)
    }

    package func prepareSkydiveSpeech() async {
        // Optional preflight. The stream always verifies the installation again before use.
        guard let configuration = try? skydiveSpeechConfiguration(),
            library.location(for: configuration.model) != nil
        else { return }
        try? await provider.prepareOnDemand(configuration)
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
    var onAudioProcessed: (Int) -> Void = { _ in }

    private(set) var recognitionTime: Duration?
    private var model: LocalSpeechModel
    private let fallback: LocalTranscriptionProvider.Fallback?
    private let dictationSpeed: LiveTextSpeed?
    private let systemAudio: Bool
    private let skydive: Bool
    private let useMetal: Bool
    private let provider: LocalTranscriptionProvider
    private let packets = AsyncStream<Data>.makeStream()
    private var worker: Task<Void, Never>?
    private var bufferedBytes = 0
    private var closed = false
    private var failure: CaptureProblem?
    private var hasConfirmedText = false
    private var minimumPauseMS = 0

    init(
        model: LocalSpeechModel, useMetal: Bool, provider: LocalTranscriptionProvider,
        dictationSpeed: LiveTextSpeed? = nil, systemAudio: Bool = false,
        fallback: LocalTranscriptionProvider.Fallback? = nil, skydive: Bool = false
    ) {
        self.fallback = fallback
        self.dictationSpeed = dictationSpeed
        self.systemAudio = systemAudio
        self.skydive = skydive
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
                if let dictationSpeed {
                    (id, model) = try await provider.startDictation(
                        model: model, useMetal: useMetal, speed: dictationSpeed, systemAudio: systemAudio,
                        fallback: fallback)
                } else {
                    id = try await provider.start(
                        model: model, useMetal: useMetal, minimumPauseMS: minimumPauseMS, skydive: skydive)
                }
                session = id
                try Task.checkCancellation()
                onReady()
                var processedBytes = 0
                for await pcm in packets.stream {
                    try Task.checkCancellation()
                    let events = try await timed { try await self.provider.push(pcm, to: id) }
                    bufferedBytes -= pcm.count
                    try Task.checkCancellation()
                    // Timestamp drafts on the decoder's 16 kHz PCM clock. The
                    // microphone may already be several packets ahead.
                    processedBytes += pcm.count
                    deliver(events, through: skydive ? Double(processedBytes) / 32 : nil)
                    if skydive { onAudioProcessed(pcm.count) }
                }
                try Task.checkCancellation()
                let tail = try await timed { try await self.provider.finish(id) }
                if !Task.isCancelled { deliver(tail) }
            } catch {
                if let session { await provider.cancel(session) }
                if !Task.isCancelled { fail(error) }
            }
        }
    }

    private func timed(_ work: @MainActor () async throws -> [LiveSegmentEvent]) async rethrows -> [LiveSegmentEvent] {
        let start = ContinuousClock.now
        defer { recognitionTime = (recognitionTime ?? .zero) + (ContinuousClock.now - start) }
        return try await work()
    }

    func push(_ data: Data) {
        guard !closed, !data.isEmpty else { return }
        // Never replay a minute of stale desktop commands if recognition falls behind.
        let limit = skydive ? 3 : 60
        guard data.count <= limit * 32_000 * (systemAudio ? 2 : 1) - bufferedBytes else {
            fail(CoreFailure("Local transcription fell behind the microphone. Choose a smaller model."))
            close()
            return
        }
        bufferedBytes += data.count
        packets.continuation.yield(data)
    }

    func stop() async -> CaptureProblem? {
        closed = true
        packets.continuation.finish()
        await worker?.value
        return failure
    }

    func close() {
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
        if let incomplete, !skydive { deliver(incomplete.segments) }
        let problem = CaptureProblem(
            active: LocalSpeech.problem(error), allowsPartialResult: !skydive && incomplete != nil && hasConfirmedText)
        failure = problem
        onFailure(problem)
    }

    private func deliver(_ events: [LiveSegmentEvent], through endMS: Double? = nil) {
        guard !events.isEmpty else { return }
        let tokens = events.map { Self.token($0, through: endMS) }
        if tokens.contains(where: { $0.isFinal && !$0.isEndpoint && !$0.text.isEmpty }) { hasConfirmedText = true }
        guard dictationSpeed != nil || skydive else {
            for token in tokens { onTokens([token]) }
            return
        }
        // Deliver final text and its endpoint together. If the endpoint is
        // delayed, Skydive can show a sealed segment as part of the draft.
        if skydive && closed { return }
        onTokens(tokens)
    }

    nonisolated static func token(_ event: LiveSegmentEvent) -> SpeechToken {
        token(event, through: nil)
    }

    nonisolated static func token(_ event: LiveSegmentEvent, through endMS: Double?) -> SpeechToken {
        switch event {
        case .speechBegan(let start):
            SpeechToken(text: "", isFinal: false, startMS: Double(start) / 16, isSpeechBegan: true)
        case .speechPause:
            SpeechToken(text: "", isFinal: false, isSpeechPause: true)
        case .partial(let start, let text):
            SpeechToken(text: text, isFinal: false, startMS: Double(start) / 16, endMS: endMS)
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
