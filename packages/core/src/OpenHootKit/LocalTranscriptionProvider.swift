import CTranscribe
import Foundation
import OpenHootModelLibrary

package struct LocalModelConfiguration: Equatable, Sendable {
    package let model: LocalSpeechModel
    package let useGPU: Bool

    package init(_ model: LocalSpeechModel, useGPU: Bool) {
        self.model = model
        self.useGPU = useGPU
    }
}

/// transcribe.cpp permits one compute call at a time across sessions that share a model.
package actor LocalTranscriptionProvider {
    private let library: SpeechModelLibrary
    private let verifier = ModelFileVerifier()
    private let loadWeights: @Sendable (URL, transcribe_backend_request) throws -> any TranscriptionWeights

    private struct ModelKey: Equatable {
        let id: String
        let backend: transcribe_backend_request

        init(_ configuration: LocalModelConfiguration) {
            id = configuration.model.id
            backend = configuration.useGPU ? TRANSCRIBE_BACKEND_METAL : TRANSCRIBE_BACKEND_CPU
        }
    }

    private struct CachedWeights {
        let key: ModelKey
        let files: [ModelFileIdentity]
        let loaded: any TranscriptionWeights
        var identity: ObjectIdentifier { ObjectIdentifier(loaded) }
    }

    private var preparationRevision = 0
    private var preferred: ModelKey?
    private var pinned: CachedWeights?
    private var onDemand: CachedWeights? {
        didSet {
            unload?.cancel()
            unload = nil
        }
    }
    private var unload: Task<Void, Never>?
    private var sessions: [UUID: (transcriber: any LocalTranscriptionSession, weights: ObjectIdentifier)] = [:]
    private var closed = false

    package init(library: SpeechModelLibrary) {
        self.init(library: library, loadWeights: GGUFModel.init(file:backend:))
    }

    init(
        library: SpeechModelLibrary,
        loadWeights: @escaping @Sendable (URL, transcribe_backend_request) throws -> any TranscriptionWeights
    ) {
        self.library = library
        self.loadWeights = loadWeights
    }

    package typealias Fallback = @Sendable (Set<String>) -> LocalSpeechModel?
    private typealias Verified = (configuration: LocalModelConfiguration, directory: URL, files: [ModelFileIdentity])

    /// Only a file preparation failure can select an alternative. Each new request tries
    /// the original choice first so a repaired installation immediately takes priority.
    private func verified(_ configuration: LocalModelConfiguration, fallback: Fallback? = nil) async throws -> Verified
    {
        var candidate = configuration
        var rejected: Set<String> = []
        var firstError: Error?
        while true {
            do {
                let result = try await library.prepareFiles(for: candidate.model, using: verifier)
                return (candidate, result.location.directory, result.identities)
            } catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                rejected.insert(candidate.model.id)
                guard let next = fallback?(rejected), !rejected.contains(next.id) else { throw firstError ?? error }
                firstError = firstError ?? error
                candidate = .init(next, useGPU: configuration.useGPU)
            }
        }
    }

    private func prefer(_ key: ModelKey?) {
        if key != preferred {
            preferred = key
            pinned = nil
            if let onDemand, onDemand.key == key {
                pinned = onDemand
                self.onDemand = nil
            }
        }
    }

    /// Keep the configured weights resident. Active sessions own their handles across a switch.
    package func prepare(_ configuration: LocalModelConfiguration?, fallback: Fallback? = nil) async throws {
        try Task.checkCancellation()
        guard !closed else { throw OpenHootKitError.ended }
        // The request may resolve to the weights we already have pinned. Change the
        // resident model only once the latest request has verified its actual choice.
        preparationRevision += 1
        guard let configuration else { return prefer(nil) }
        let revision = preparationRevision
        do {
            let ready = try await verified(configuration, fallback: fallback)
            try Task.checkCancellation()
            guard revision == preparationRevision else { return }
            guard !closed else { throw OpenHootKitError.ended }
            prefer(ModelKey(ready.configuration))
            _ = try load(ready.configuration, at: ready.directory, files: ready.files, forCapture: false)
        } catch {
            if revision == preparationRevision, !Task.isCancelled { prefer(nil) }
            throw error
        }
    }

    private func load(
        _ configuration: LocalModelConfiguration, at directory: URL, files: [ModelFileIdentity], forCapture: Bool
    ) throws -> any TranscriptionWeights {
        let model = configuration.model
        let key = ModelKey(configuration)
        try Task.checkCancellation()
        guard !closed else { throw OpenHootKitError.ended }
        guard model.engine == .transcribeCpp, let file = model.files.first else {
            throw OpenHootKitError.inferenceFailed("Choose a dictation model to recognize speech.")
        }
        let url = directory.appending(path: file.name)
        let isPreferred = preferred == key
        if let cached = isPreferred ? pinned : onDemand, cached.key == key, cached.files == files {
            if forCapture, cached.loaded.requiresExclusiveSession,
                sessions.values.contains(where: { $0.weights == cached.identity })
            {
                // Qwen keeps the PCM, acoustic windows and decoder KV in each session.
                // Other native streams can mutate their model and need independent handles.
                return try loadWeights(url, key.backend)
            }
            return cached.loaded
        }
        if isPreferred { pinned = nil } else { onDemand = nil }
        let loaded = try loadWeights(url, key.backend)
        let entry = CachedWeights(key: key, files: files, loaded: loaded)
        if isPreferred { pinned = entry } else { onDemand = entry }
        return loaded
    }

    /// `minimumPauseMS` is the shortest silence that ends an utterance in this session.
    package func start(
        model: LocalSpeechModel, useMetal: Bool, partials: Bool = true, minimumPauseMS: Int = 0,
        dictationSpeed: LiveTextSpeed? = nil
    ) async throws -> UUID {
        let ready = try await verified(.init(model, useGPU: useMetal))
        return try open(ready) { recognizer in
            if dictationSpeed == .finalOnly { return FinalOnlyTranscriber(model: model, recognizer: recognizer) }
            return try AudioStreamTranscriber(
                model: model, recognizer: recognizer, offlinePartials: partials,
                minimumPauseMS: minimumPauseMS, dictationSpeed: dictationSpeed)
        }
    }

    package func startTracks(
        model: LocalSpeechModel, useMetal: Bool, capture: TrackCapture, fallback: Fallback? = nil,
        scoreWords: Bool = false, earlyReview: Bool = false
    ) async throws -> (id: UUID, model: LocalSpeechModel) {
        let ready = try await verified(.init(model, useGPU: useMetal), fallback: fallback)
        let actual = ready.configuration.model
        let id = try open(ready) { recognizer in
            try DictationTrackTranscriber(
                model: actual, recognizer: recognizer, capture: capture,
                scoreWords: scoreWords && useMetal, earlyReview: earlyReview && useMetal)
        }
        return (id, actual)
    }

    private func open(
        _ ready: Verified, makeSession: (any LocalRecognizer) throws -> any LocalTranscriptionSession
    ) throws -> UUID {
        // A failed session or detector initialization can leave newly loaded weights idle.
        defer { unloadWhenIdle() }
        // Borrow the weights and register this session in one actor turn.
        let loaded = try load(ready.configuration, at: ready.directory, files: ready.files, forCapture: true)
        let recognizer = try loaded.makeRecognizer()
        let id = UUID()
        let transcriber = try makeSession(recognizer)
        let identity = ObjectIdentifier(loaded)
        sessions[id] = (transcriber, identity)
        if identity == onDemand?.identity {
            unload?.cancel()
            unload = nil
        }
        return id
    }

    package func push(_ pcm: Data, to id: UUID) throws -> [LiveSegmentEvent] {
        guard let session = sessions[id]?.transcriber else { throw OpenHootKitError.ended }
        return try Self.push(
            pcm, channels: session.channelCount, meeting: (session as? DictationTrackTranscriber)?.meeting == true,
            append: session.append)
    }

    static func push(
        _ pcm: Data, channels: Int, meeting: Bool, append: ([Float]) throws -> [LiveSegmentEvent]
    ) throws -> [LiveSegmentEvent] {
        // A socket client can coalesce packets. Keep the VAD and native decoder inputs bounded.
        var events: [LiveSegmentEvent] = []
        let frameBytes = 2 * channels
        guard pcm.count.isMultiple(of: frameBytes) else {
            throw OpenHootKitError.inferenceFailed("The audio packet contains an incomplete PCM frame.")
        }
        let chunkBytes = 2 * AudioClip.sampleRate * frameBytes
        for start in stride(from: pcm.startIndex, to: pcm.endIndex, by: chunkBytes) {
            try Task.checkCancellation()
            let bytes = pcm[start..<min(start + chunkBytes, pcm.endIndex)]
            let batch = try append(AudioClip.samples(from: bytes))
            // No events means no change. Even an empty partial explicitly replaces the last draft.
            if meeting, !batch.isEmpty {
                while let last = events.last {
                    if case .dictationParagraph(_, _, _, true) = last { break }
                    events.removeLast()
                }
            }
            events += batch
        }
        return events
    }

    /// Read the newest complete prefix atomically with the events from this same decoder push.
    package func pushWithReview(_ pcm: Data, to id: UUID) throws
        -> (events: [LiveSegmentEvent], prefix: (text: String, endSample: Int)?, settledDraft: String?)
    {
        let events = try push(pcm, to: id)
        let track = sessions[id]?.transcriber as? DictationTrackTranscriber
        let live = sessions[id]?.transcriber as? AudioStreamTranscriber
        return (events, track?.takeReviewPrefix(), live?.settledDraft)
    }

    package func finish(_ id: UUID) throws -> [LiveSegmentEvent] {
        try finishWithReview(id).events
    }

    package func finishWithReview(_ id: UUID, vocabulary: [String] = [], savedVocabulary: [String] = []) throws
        -> (events: [LiveSegmentEvent], windows: [LocalRecognitionRisk]?)
    {
        guard let session = sessions.removeValue(forKey: id)?.transcriber else { throw OpenHootKitError.ended }
        defer { unloadWhenIdle() }
        guard let track = session as? DictationTrackTranscriber else { return (try session.finish(), nil) }
        let events = try track.finish(vocabulary: vocabulary, savedVocabulary: savedVocabulary)
        return (events, track.reviewWindows)
    }

    package func cancel(_ id: UUID) {
        sessions[id] = nil
        unloadWhenIdle()
    }

    /// Release Metal resources before the native backend's process-exit handlers run.
    package func shutdown() {
        closed = true
        sessions.removeAll()
        pinned = nil
        onDemand = nil
    }

    /// On-demand models keep the short idle grace period. Settings own the configured model's lifetime.
    private func unloadWhenIdle() {
        guard !closed, unload == nil, let id = onDemand?.identity,
            !sessions.values.contains(where: { $0.weights == id })
        else { return }
        unload = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
            await self?.releaseIdleWeights()
        }
    }

    private func releaseIdleWeights() {
        guard !Task.isCancelled else { return }
        onDemand = nil
    }
}

enum OpenHootKitError: LocalizedError {
    case ended
    case inferenceFailed(String)
    case outputTruncated(String)

    var errorDescription: String? {
        switch self {
        case .ended: "The local transcription session has ended."
        case .inferenceFailed(let message): message
        case .outputTruncated: IncompleteLocalTranscript.message
        }
    }
}
