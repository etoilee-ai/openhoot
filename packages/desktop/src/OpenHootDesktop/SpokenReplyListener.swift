import Foundation
import OpenHootContracts
import OpenHootInterface

/// Whether the card on show hears a spoken reply, and what became of the last one heard.
package enum SpokenReplyState: Equatable {
    case preparing, listening
    /// The words of a reply still being spoken, as they come (owner 2026-12-04); `tentative` may
    /// still change.
    case hearing(String, tentative: String)
    /// Heard this; the model is judging what it means for the card.
    case judging(String)
    /// Heard this, a clear reply the card acts on.
    case heard(String)
    /// Heard this, which was not a clear reply to the card: listening for another.
    case unclear(String)
    /// The model could not judge this: the buttons decide, or the person speaks again.
    case failed(String)
    /// The listening window ran out without a reply, and the card offers to listen again.
    case ended
    case paused
    case unavailable
}

/// A card on the island that waits for the person's reply (owner 2026-12-03).
package enum ReplyCard: Hashable, Sendable {
    /// OpenHoot Computer Use asks before an action that cannot be taken back.
    case confirmation(UUID)
    /// A task's question, at the revision that asked it.
    case question(taskID: String, revision: Int)

    /// A confirmation also hears a spoken task's capture. A question leaves that speech to the
    /// detector, which decides whether it answers the question or asks for something new.
    var hearsCapture: Bool {
        if case .confirmation = self { true } else { false }
    }
}

/// Collect whole utterances from 100 ms microphone frames. Start at a fresh silence after each
/// presentation or route change so the end of an earlier sentence cannot answer the card.
struct ReplyUtterance {
    /// Twenty seconds of frames, `ReviewSpeechSession.maximumUtteranceMS`: an open answer takes
    /// longer than "confirm". A longer utterance is dropped whole.
    static let maximumFrames = 200
    private var quiet = 0
    private(set) var armed = false
    private var frames: [Data] = []
    private var previous: Data?
    /// What the last frame added to the utterance being spoken, `offset` bytes into it: the frame,
    /// and the one before it when the utterance began.
    private(set) var added: [Data] = []
    private(set) var offset = 0
    private var bytes = 0

    /// An utterance has begun and not yet ended.
    var collecting: Bool { !frames.isEmpty }

    mutating func append(_ frame: Data, audible: Bool) -> [Data]? {
        added = []
        offset = bytes
        quiet = audible ? 0 : min(quiet + 1, 8)
        guard armed else {
            armed = quiet >= 4
            previous = frame
            return nil
        }
        if frames.isEmpty && !audible {
            previous = frame
            return nil
        }
        if frames.isEmpty {
            bytes = 0
            offset = 0
            if let previous { add(previous) }
        }
        add(frame)
        if quiet == 8 {
            let complete = frames
            frames.removeAll()
            previous = frame
            return complete
        }
        if frames.count >= Self.maximumFrames { self = ReplyUtterance() }
        return nil
    }

    private mutating func add(_ frame: Data) {
        frames.append(frame)
        added.append(frame)
        bytes += frame.count
    }
}

/// This listener only accepts physical microphone frames while the island shows a card waiting for
/// the person's reply. A live capture supplies its existing input to a confirmation. Between
/// captures the listener owns a temporary mic for `listenWindow` after the card appears or after the
/// last reply it did not act on (owner 2026-12-04), and longer only to finish an utterance already
/// begun or to hear what the model made of it. Each utterance's audio goes to the core while it is
/// spoken, so the card shows its words as they come. The core transcribes each reply and the
/// selected intent model judges it against the card (owner 2026-12-04); no words are matched here.
@MainActor package final class SpokenReplyListener {
    package enum Input { case idle, capture, unavailable }
    package var input: Input = .unavailable {
        didSet { if input != oldValue, let card { begin(card, context: context) } }
    }
    package var connected = false {
        didSet { if connected != oldValue, let card { begin(card, context: context) } }
    }
    package var send: ((AppMessage) -> Void)?
    package var onState: ((SpokenReplyState) -> Void)?
    /// A clear reply to the card: confirm, cancel, an option or an answer in the heard words.
    package var onDecision: ((ReviewSpeechDecision, _ heard: String, ReplyCard) -> Void)?
    package private(set) var card: ReplyCard?
    package private(set) var state = SpokenReplyState.unavailable

    private let audioInput: AudioInputCoordinator
    private let meter: LevelMeter
    private let recognitionTimeout: Duration
    private let judgeTimeout: Duration
    private let listenWindow: Duration
    private var context: ReviewSpeechCard?
    private var canRetryIdle = true
    private var receiving = false
    private var generation = UUID()
    private var armedAt = AudioSampleBoundary.now
    private var started = false
    private var windowEnded = false
    private var setup: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var window: Task<Void, Never>?
    private var microphone: CaptureAudioSession?
    private var utterance = ReplyUtterance()

    /// `meter` follows the temporary mic, so the card's waveform answers the sound of the speaker.
    package init(
        recognitionTimeout: Duration = .seconds(15), judgeTimeout: Duration = .seconds(30),
        listenWindow: Duration = .seconds(30), meter: LevelMeter = LevelMeter(),
        microphone: AudioInputCoordinator
    ) {
        self.recognitionTimeout = recognitionTimeout
        self.judgeTimeout = judgeTimeout
        self.listenWindow = listenWindow
        self.meter = meter
        audioInput = microphone
    }

    /// `context` is what the model reads about the card; a card without one is not listened to.
    package func begin(_ card: ReplyCard?, context: ReviewSpeechCard?) {
        if card != self.card { canRetryIdle = true }
        stop()
        self.card = card
        self.context = card == nil ? nil : context
        guard let card, self.context != nil, connected, input != .unavailable else { return }
        guard input == .idle || card.hearsCapture else {
            return setState(.paused)
        }
        receiving = true
        armedAt = AudioSampleBoundary.now
        setState(.preparing)
        guard input == .idle else { return }
        guard let mic = audioInput.idleReply() else { return stop() }
        microphone = mic
        let session = generation
        startWindow()
        setup = Task { [meter] in
            let allowed = await mic.authorize()
            guard generation == session, mic.isCurrent else { return }
            guard allowed else { return stop() }
            do {
                try mic.listen(
                    meter: meter,
                    onFrame: { [weak self] frame in
                        guard let self, self.generation == session else { return }
                        self.receive(frame.bytes)
                    },
                    onFailure: { [weak self] _ in
                        guard let self, self.generation == session else { return }
                        self.stop()
                    })
            } catch {
                stop()
            }
        }
    }

    /// "Listen again" after the window ran out, or after the model could not judge a reply.
    package func listenAgain() {
        guard let card else { return }
        switch state {
        case .ended, .failed: begin(card, context: context)
        default: return
        }
    }

    package func captured(_ frame: SampledAudioFrame) {
        guard input == .capture, frame.sampledAt >= armedAt else { return }
        receive(frame.bytes)
    }

    private func receive(_ frame: Data) {
        guard receiving, timeout == nil, frame.count == Wire.frameBytes else { return }
        // After arming, the helper already receives this capture's PCM on its normal stream.
        if input == .capture && started { return }
        let audible = frame.withUnsafeBytes {
            LevelMeter.rms($0.bindMemory(to: Int16.self)) > 0.006
        }
        let wasArmed = utterance.armed
        let frames = utterance.append(frame, audible: audible)
        if !started && utterance.armed, let context {
            started = true
            send?(.reviewSpeechStart(id: generation, capturing: input == .capture, card: context))
        }
        // What the last reply came to stays on the card until the next one is heard.
        if wasArmed != utterance.armed, state == .preparing || state == .listening {
            setState(utterance.armed ? .listening : .preparing)
        }
        guard input == .idle else { return endWindowIfIdle() }
        let session = generation
        if started, !utterance.added.isEmpty {
            send?(
                .reviewSpeechAudio(
                    id: session, pcm: Self.joined(utterance.added), offset: utterance.offset))
        }
        guard let frames else {
            // An utterance dropped for its length takes its words off the card.
            if case .hearing = state, !utterance.collecting {
                setState(utterance.armed ? .listening : .preparing)
            }
            return endWindowIfIdle()
        }
        send?(.reviewSpeechClip(id: session, pcm: Self.joined(frames)))
        if case .hearing = state {} else { setState(.preparing) }
        timeout = Task {
            do { try await Task.sleep(for: recognitionTimeout) } catch { return }
            result(nil, session: session, retryable: true)
        }
    }

    /// The words of the reply being spoken, as the core hears them.
    package func partial(_ text: String, tentative: String, session: UUID) {
        guard session == generation, started else { return }
        switch state {
        case .preparing, .listening, .hearing, .unclear:
            setState(.hearing(text, tentative: tentative))
        default: return
        }
    }

    /// What the core heard. Between captures the microphone waits on the model's decision before
    /// it hears another utterance.
    package func result(_ text: String?, session: UUID, retryable: Bool = false) {
        guard session == generation, started, let card else { return }
        guard let text else {
            guard retryable, input == .idle, timeout != nil, canRetryIdle else { return stop() }
            canRetryIdle = false
            // Cancel the expired clip and change its ID before listening for a fresh utterance.
            begin(card, context: context)
            return
        }
        if input == .idle {
            guard timeout != nil else { return }
            timeout?.cancel()
            timeout = nil
            utterance = ReplyUtterance()
        }
        // Nothing that could reply was said: keep listening, for a whole window again.
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            if case .hearing = state { setState(.listening) }
            if input == .idle { startWindow() }
            return
        }
        setState(.judging(text))
        guard input == .idle else { return }
        timeout = Task {
            do { try await Task.sleep(for: judgeTimeout) } catch { return }
            decided(text, .unavailable, session: session)
        }
    }

    /// What the model made of a heard reply. A clear reply goes to the card; an unclear one leaves
    /// it listening for another; a reply no model could judge ends listening to the card.
    package func decided(_ text: String, _ decision: ReviewSpeechDecision, session: UUID) {
        guard session == generation, started, let card else { return }
        if input == .idle {
            guard timeout != nil else { return }
            timeout?.cancel()
            timeout = nil
            utterance = ReplyUtterance()
        }
        switch decision {
        case .unclear:
            setState(.unclear(text))
            // Each reply not acted on leaves a whole window for the next (owner 2026-12-04).
            if input == .idle { startWindow() }
        case .unavailable: return stop(failed: text)
        case .confirm, .cancel, .option, .answer:
            setState(.heard(text))
            onDecision?(decision, text, card)
        }
        // The reply may have closed the card; otherwise a window that ran out meanwhile ends now.
        if self.card == card { endWindowIfIdle() }
    }

    private func startWindow() {
        window?.cancel()
        windowEnded = false
        let session = generation
        window = Task { [weak self, listenWindow] in
            do { try await Task.sleep(for: listenWindow) } catch { return }
            guard let self, self.generation == session else { return }
            self.windowEnded = true
            self.endWindowIfIdle()
        }
    }

    private static func joined(_ frames: [Data]) -> Data {
        var pcm = Data(capacity: frames.count * Wire.frameBytes)
        for frame in frames { pcm.append(frame) }
        return pcm
    }

    /// The window ends between utterances: never in the middle of one, nor while it is recognized.
    private func endWindowIfIdle() {
        guard windowEnded, input == .idle, timeout == nil, !utterance.collecting else { return }
        stop(ended: true)
    }

    private func setState(_ value: SpokenReplyState) {
        state = value
        onState?(value)
    }

    private func stop(ended: Bool = false, failed heard: String? = nil) {
        if started { send?(.reviewSpeechStop(id: generation)) }
        receiving = false
        started = false
        windowEnded = false
        generation = UUID()
        setup?.cancel()
        setup = nil
        timeout?.cancel()
        timeout = nil
        window?.cancel()
        window = nil
        microphone?.stop()
        microphone = nil
        utterance = ReplyUtterance()
        setState(heard.map(SpokenReplyState.failed) ?? (ended ? .ended : .unavailable))
    }
}
