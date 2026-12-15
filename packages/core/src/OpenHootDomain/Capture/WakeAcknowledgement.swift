import Foundation

/// Speculative audio feedback only. Task authorization remains with the detector and ledger.
/// Once acknowledged, a wake listens to whoever called (owner decision 2026-11-18, #70). At each
/// speech endpoint it asks whether the caller is still talking: if so it keeps listening, otherwise
/// their request is judged, and the caller speaking again before that judgement lands withdraws it,
/// like a debounce. It ends when the request becomes a task, when the caller says nothing for
/// `quietLimit` (not while the judgement of their request is still running, and never for a voice
/// task), at its longest wait, or when the capture stops. Other people talking or the transcript being revised neither end nor
/// extend it.
package struct WakeAcknowledgement {
    package init() {}

    /// The longest a wake waits for its request, from the first acknowledgement.
    package static let longestWait = 60_000.0
    /// The caller says nothing for this long, after the wake or after their last words: no request
    /// is coming. Not for a spoken task (owner 2026-12-06): transcribed words are not microphone
    /// silence, and a local model's words can lag the speaker by seconds, so this cut a request
    /// off while it was still being said. A spoken task ends at its pause, the shortcut or its
    /// longest wait.
    package static let quietLimit = 4_000.0
    /// A spoken task's person pauses at least this long before an endpoint says their request is
    /// finished (owner 2026-12-05, between the 2 s of 2026-12-03, which felt slow, and 1 s, which
    /// cut in; kept on 2026-12-06): a breath or a short hesitation mid-request is not the end.
    package static let requestPause = 1_500

    package struct Turn: Equatable {
        package let id: String
        package let start: Int
        package let end: Int
    }

    package private(set) var turn: Turn?
    /// A judgement of the caller's request is still running: the wake does not go quiet meanwhile,
    /// so its answer can still be associated. Set by the owner of detection requests.
    package var judging = false
    /// Which speech run the live call starts in, to tell a revision of that call from a new one.
    private var turnRun: Int?
    private var lastAnnouncedStart = -1
    private var candidate: (start: Int, words: String, speaker: String?, since: Double, run: Int)?
    private var expiresAt: Double = 0
    /// The speaker label of the latest call; nil when diarization gave none.
    private var caller: String?
    /// What the caller said after the name, letters and digits only, and when that last changed.
    private var callerWords = ""
    private var callerChangedAt: Double = 0
    /// The caller's words when their request was last judged.
    private var judgedWords: String?
    /// Listening started without the name, as a spoken task: quiet does not end it.
    private var invoked = false

    package mutating func cancel() {
        turn = nil
        turnRun = nil
        candidate = nil
        caller = nil
        callerWords = ""
        judgedWords = nil
        judging = false
        invoked = false
    }

    /// At a speech endpoint: true once the caller has said something after the name that no
    /// judgement has seen, and is not already talking again. `after` holds the tokens that follow
    /// the endpoint in its frame; the caller's words in them mean the endpoint fell at a breath
    /// mid-request, and the wake keeps listening for the next one. Words after a judged endpoint
    /// make the request longer, and the next endpoint judges it again.
    package mutating func finishedAtEndpoint(after: [SpeechToken]) -> Bool {
        guard turn != nil, !callerWords.isEmpty, callerWords != judgedWords,
            !after.contains(where: {
                !$0.text.hasPrefix("<") && owns($0.speaker)
                    && !TaskLedger.words($0.text).isEmpty
            })
        else { return false }
        judgedWords = callerWords
        return true
    }

    /// The caller has said nothing new since their request was judged.
    package var settled: Bool { judgedWords != nil && judgedWords == callerWords }

    /// The caller spoke again after their request was judged: an answer to the shorter request no
    /// longer covers what they asked.
    package var resumed: Bool { judgedWords.map { $0 != callerWords } ?? false }

    /// A run without a speaker label, or a call without one, counts as the caller's: an unknown
    /// label cannot show that somebody else is talking.
    private func owns(_ speaker: String?) -> Bool {
        caller == nil || speaker == nil || speaker == caller
    }

    /// `now` is monotonic milliseconds. Text stability is not microphone silence.
    @discardableResult
    package mutating func update(_ speech: [Speech], endpoint: Bool, now: Double) -> Bool {
        let words = speech.map { TaskLedger.words($0.text) }
        let all = words.joined()
        // Words in this frame count before the quiet limit is checked; a call announced or moved
        // below is followed again from its new place.
        follow(speech, words: words, now: now)
        expire(now: now)
        defer { follow(speech, words: words, now: now) }
        guard let latest = speech.last, let call = Self.call(in: speech) else {
            candidate = nil
            return false
        }
        let text = call.text
        let match = call.name
        let start = all.count - words.suffix(call.runs).joined().count + call.lead
        let run = speech.count - call.runs
        let wake = TaskLedger.words(String(text[match]))
        if let active = turn, run == turnRun {
            // The live call itself was revised: words before the name changed length ("um um um,
            // Hey Catch" -> "um, Hey Catch, help"). Follow the name to where the words now put it,
            // keeping its id and deadline, so the request after it still binds to this wake.
            let moved = Turn(id: active.id, start: start, end: start + wake.count)
            if moved != active {
                turn = moved
                lastAnnouncedStart = start
            }
            candidate = nil
            return false
        }
        guard start > lastAnnouncedStart else {
            candidate = nil
            return false
        }
        let explicitWake = wake == "heycatch" || wake == "嘿catch"
        let rest = String(text[match.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        let isolated = TaskLedger.words(rest).isEmpty
        let addressed = rest.first.map { ",，:：".contains($0) } ?? false
        guard explicitWake || isolated || addressed else {
            candidate = nil
            return false
        }
        if candidate?.start != start || candidate?.words != wake
            || candidate?.speaker != latest.speaker
        {
            candidate = (start, wake, latest.speaker, now, run)
        }
        guard
            explicitWake || addressed || endpoint
                || now - (candidate?.since ?? now) >= 300
        else { return false }
        return announce(now: now)
    }

    /// Hesitation sounds that may come before the name: "呃，Hey Catch".
    private static let filler =
        "^(?:(?:呃|嗯|啊|哎|诶|欸|唉|哦|噢|额)[\\s,，.。、!！…]*|(?:um|uh|er|ah|oh|hm+)[\\s,，.。!！…]+)*"

    /// `text` after the hesitation it starts with ("呃，帮我看一下" -> "帮我看一下"); empty when it is
    /// nothing but hesitation ("嗯，呃。", "um, uh").
    package static func withoutLeadingHesitation(_ text: String) -> String {
        let padded = text.trimmingCharacters(in: .whitespacesAndNewlines) + " "
        let start =
            padded.range(of: filler, options: [.regularExpression, .caseInsensitive])?.upperBound
            ?? padded.startIndex
        return String(padded[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static let name =
        "^(?:hey[\\s,，]+|嘿[\\s,，]*)?catch(?=$|[\\s,，.!?。！？:：]|[\\p{Han}])"

    /// The name at the start of the latest speech run, after any hesitation. When a change of speaker
    /// label or a break splits the name ("嘿 Cat" | "ch。"), an unfinished run before the latest one is
    /// read together with it. `text` starts after the hesitation, whose words number `lead`, and
    /// covers the last `runs` runs.
    private static func call(in speech: [Speech]) -> (
        lead: Int, text: String, name: Range<String.Index>, runs: Int
    )? {
        for runs in 1...min(2, speech.count) {
            if runs == 2,
                speech[speech.count - 2].text.range(
                    of: "[。！？.!?…]\\s*$", options: .regularExpression) != nil
            {
                break
            }
            let joined = speech.suffix(runs).map(\.text).joined()
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let body =
                joined.range(of: filler, options: [.regularExpression, .caseInsensitive])?
                .upperBound ?? joined.startIndex
            let text = String(joined[body...])
            guard
                let found = text.range(of: name, options: [.regularExpression, .caseInsensitive])
            else { continue }
            return (TaskLedger.words(String(joined[..<body])).count, text, found, runs)
        }
        return nil
    }

    @discardableResult
    package mutating func tick(now: Double) -> Bool {
        expire(now: now)
        guard let candidate, now - candidate.since >= 300 else { return false }
        return announce(now: now)
    }

    private func live(at now: Double) -> Bool {
        guard now < expiresAt else { return false }
        return invoked || (judging && judgedWords != nil)
            || now - callerChangedAt < Self.quietLimit
    }

    /// Follow what the caller says after the name: any change is speech.
    private mutating func follow(_ speech: [Speech], words: [String], now: Double) {
        guard let turn else { return }
        var offset = 0
        var said = ""
        for (item, runWords) in zip(speech, words) {
            defer { offset += runWords.count }
            guard offset + runWords.count > turn.end, owns(item.speaker) else { continue }
            said += runWords.dropFirst(max(0, turn.end - offset))
        }
        guard said != callerWords else { return }
        callerWords = said
        callerChangedAt = now
    }

    private mutating func expire(now: Double) {
        guard turn != nil, !live(at: now) else { return }
        // A repeated bare name already being considered before the deadline must not
        // restart listening when its stability timer completes after the deadline.
        if let candidate { lastAnnouncedStart = max(lastAnnouncedStart, candidate.start) }
        cancel()
    }

    private mutating func announce(now: Double) -> Bool {
        guard let candidate else { return false }
        // A repeated call while still waiting belongs to the same audible acknowledgement.
        // Move the span so an older in-flight detector result cannot consume this new call.
        let previousID = turn?.id
        lastAnnouncedStart = candidate.start
        turn = Turn(
            id: previousID ?? UUID().uuidString,
            start: candidate.start, end: candidate.start + candidate.words.count)
        turnRun = candidate.run
        // One longest wait per audible acknowledgement, including repeated calls.
        if previousID == nil { expiresAt = now + Self.longestWait }
        // The latest call names whom the wake listens to, and its request starts after it.
        caller = candidate.speaker
        callerWords = ""
        callerChangedAt = now
        judgedWords = nil
        self.candidate = nil
        return previousID == nil
    }

    /// Listening that starts without the name, as a spoken task does (docs/design/core/behavior.md,
    /// 语音任务): everything said from word `start` on is the request, from anyone. Quiet does not
    /// end it (`quietLimit`); its longest wait does. Returns the turn's id.
    package mutating func invoke(at start: Int, now: Double) -> String {
        cancel()
        invoked = true
        let id = UUID().uuidString
        turn = Turn(id: id, start: start, end: start)
        lastAnnouncedStart = max(lastAnnouncedStart, start - 1)
        expiresAt = now + Self.longestWait
        callerChangedAt = now
        return id
    }

    /// Listening goes on with nothing heard yet: the transcript is not there yet, or it was rebuilt
    /// after a reconnect or a gap. The turn keeps its id and longest wait; what the caller said is
    /// followed afresh and judged again at their next endpoint. The quiet limit starts at `now`.
    package mutating func relisten(now: Double) {
        guard turn != nil else { return }
        candidate = nil
        callerWords = ""
        judgedWords = nil
        callerChangedAt = now
    }
}
