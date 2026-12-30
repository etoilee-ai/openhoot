import Foundation
import OpenHootContracts
import OpenHootInterface

/// Whether the card on show hears a spoken reply, and what became of the last one heard.
package enum SpokenReplyState: Equatable {
    case preparing, listening
    /// The clip has been submitted and no live words are available yet.
    case transcribing
    /// The words of a reply still being spoken, as they come (owner 2026-12-04); `tentative` may
    /// still change.
    case hearing(String, tentative: String)
    /// The helper is routing this transcript to the current card.
    case judging(String)
    /// The transcript was delivered to the card.
    case heard(String)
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
    case question(TaskQuestionReference)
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

/// All cards pause during dictation or a spoken task. Only a dedicated microphone session
/// may supply a reply to the visible card. It streams audio for previews, then sends the whole
/// clip. The first nonempty final transcript belongs to this card and session only.
@MainActor package final class SpokenReplyListener {
    package enum Input { case idle, capture, unavailable }
    package var input: Input = .unavailable {
        didSet {
            guard input != oldValue, let card else { return }
            switch state {
            case .judging(let heard):
                // Switching microphones ends the helper's review. Keep the completed reply.
                decided(heard, .answer, session: generation)
            case .heard, .ended: break
            default: begin(card, context: context)
            }
        }
    }
    package var connected = false {
        didSet {
            guard connected != oldValue, let card, state != .ended else { return }
            begin(card, context: context)
        }
    }
    package var send: ((AppMessage) -> Void)?
    package var onState: ((SpokenReplyState) -> Void)?
    /// Deliver a reply exactly once, with its transcript even when it chooses a button.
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
    private var generation = UUID()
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
        guard self.context != nil, connected, input != .unavailable else { return }
        guard input == .idle else { return setState(.paused) }
        setState(.preparing)
        guard let mic = audioInput.idleReply() else { return stop() }
        microphone = mic
        let session = generation
        startWindow()
        setup = Task { [self, meter] in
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

    /// "Listen again" after the window ran out, or after listening failed.
    package func listenAgain() {
        guard let card, state == .ended || state == .unavailable else { return }
        begin(card, context: context)
    }

    package func suspendForMeeting() {
        // An ordinary input switch submits an already transcribed reply.
        // Cancel its pending decision before giving the meeting the microphone.
        stopListening()
        input = .unavailable
    }

    /// The person closed the microphone; the card can listen again.
    package func stopListening() {
        switch state {
        case .preparing, .listening, .transcribing, .hearing, .judging, .paused: stop(.ended)
        default: break
        }
    }

    private func receive(_ frame: Data) {
        guard input == .idle, timeout == nil, frame.count == Wire.frameBytes else { return }
        let audible = frame.withUnsafeBytes {
            LevelMeter.rms($0.bindMemory(to: Int16.self)) > 0.006
        }
        let wasArmed = utterance.armed
        let frames = utterance.append(frame, audible: audible)
        if !started && utterance.armed, let context {
            started = true
            send?(.reviewSpeechStart(id: generation, capturing: false, card: context))
        }
        if wasArmed != utterance.armed, state == .preparing || state == .listening {
            setState(utterance.armed ? .listening : .preparing)
        }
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
        if state == .listening { setState(.transcribing) }
        timeout = Task {
            do { try await Task.sleep(for: recognitionTimeout) } catch { return }
            result(nil, session: session, retryable: true)
        }
    }

    /// The words of the reply being spoken, as the core hears them.
    package func partial(_ text: String, tentative: String, session: UUID) {
        guard session == generation, started else { return }
        switch state {
        case .listening, .transcribing, .hearing:
            setState(.hearing(text, tentative: tentative))
        default: return
        }
    }

    /// Do not let later speech replace the first reply while the helper routes it.
    package func result(_ text: String?, session: UUID, retryable: Bool = false) {
        guard session == generation, started, let card else { return }
        if case .judging(let heard) = state {
            if text == nil { decided(heard, .answer, session: session) }
            return
        }
        guard let text else {
            guard retryable, timeout != nil, canRetryIdle else { return stop() }
            canRetryIdle = false
            // Cancel the expired clip and change its ID before listening for a fresh utterance.
            begin(card, context: context)
            return
        }
        guard timeout != nil else { return }
        timeout?.cancel()
        timeout = nil
        utterance = ReplyUtterance()
        // The fresh utterance needs another pause before it can accept a reply.
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            setState(.preparing)
            startWindow()
            return
        }
        // Once the transcript is final, no more audio belongs to this reply.
        microphone?.stop()
        microphone = nil
        setState(.judging(text))
        timeout = Task {
            do { try await Task.sleep(for: judgeTimeout) } catch { return }
            decided(text, .answer, session: session)
        }
    }

    /// A timeout or an interrupted review returns the transcript without authorizing an action.
    /// Retire this session before delivery so late decisions cannot reach this or the next card.
    package func decided(_ text: String, _ decision: ReviewSpeechDecision, session: UUID) {
        guard session == generation, started, let card, state == .judging(text) else { return }
        stop(.heard(text))
        onDecision?(decision, text, card)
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
        stop(.ended)
    }

    private func setState(_ value: SpokenReplyState) {
        state = value
        onState?(value)
    }

    private func stop(_ finalState: SpokenReplyState = .unavailable) {
        if started { send?(.reviewSpeechStop(id: generation)) }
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
        setState(finalState)
    }
}
