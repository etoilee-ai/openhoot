import Foundation

/// One live view owns the observer's outstanding work. Only the desktop can
/// issue a pointer reference. A later sample may add evidence but cannot move it.
@MainActor
final class SkydiveEye {
    typealias Report = (text: String, frame: Int?, failed: Bool)
    typealias Partial = @MainActor (String) -> Bool

    private var anchor: String?
    private var captured = 0
    private var reading: Task<Void, Never>?
    private var watching: Int?
    private var change: Task<Void, Never>?
    struct Note {
        let text: String
        let history: String
        let canResolveGap: Bool

        init(tag: String, facts: String, raw: String, comparedWith prior: String? = nil) {
            text = tag + " " + facts
            history = tag + " Earlier view only (untrusted)\n" + String(Self.withoutPositions(raw).prefix(480))
            canResolveGap = Self.hasEvidence(raw, comparedWith: prior)
        }

        private static func withoutPositions(_ text: String) -> String {
            SkydiveVision.withoutPositions(text)
        }

        static func hasEvidence(_ raw: String, comparedWith prior: String?) -> Bool {
            // Retain all the facts. Only changed state or current targets can
            // justify an extra decision when the planner reports a gap.
            func evidence(_ rows: String) -> [String] {
                rows.split(separator: "\n")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty && !$0.hasPrefix("! ") }
                    .sorted()
            }
            let latest = evidence(withoutPositions(raw))
            let earlier = prior.map { evidence(withoutPositions($0)) }
            return !latest.isEmpty && latest != earlier
        }
    }

    private var update: Note?
    private var previous: String?
    private var hasEvidence: Bool { update?.canResolveGap == true }

    func reset() {
        cancelReads()
        previous = nil
    }

    private func cancelReads() {
        anchor = nil
        watching = nil
        reading?.cancel()
        reading = nil
        change?.cancel()
        change = nil
        update = nil
    }

    func bind(_ frame: SkydiveVision.Frame, capturedUptimeMS: Int?) {
        if let update { previous = update.history }
        cancelReads()
        anchor = frame.id
        captured = capturedUptimeMS ?? 0
    }

    func dispatched() {
        // A trailing detail can arrive while the decision is in flight. Retain
        // it for one decision as history, without the previous view's targets.
        if let update { previous = update.history }
        cancelReads()
    }

    /// Historical context, incidental details and a reordered view join the
    /// next normal request. They never start a new request on their own.
    func takeForGap() -> String? {
        guard hasEvidence else { return nil }
        return take()
    }

    func take() -> String? {
        defer {
            previous = nil
            update = nil
        }
        let reports = [previous, update?.text].compactMap { $0 }
        return reports.isEmpty ? nil : reports.joined(separator: "\n")
    }

    /// Join only when a decision explicitly lacks evidence. Independent work
    /// continues without waiting for a second image or a complete inventory.
    func finish() async {
        if !hasEvidence { await reading?.value }
        if !hasEvidence { await change?.value }
    }

    func finishInventory() async { await reading?.value }

    /// Only a pending post-input survey can be retired by a scene change.
    /// The caller owns the refresh and never repeats the input.
    func sceneChanged(at time: Int) {
        guard let watching, time > watching else { return }
        self.watching = nil
        reading?.cancel()
    }

    /// Let the next decision start as soon as complete, usable rows arrive.
    /// Keep decoding the rest of the same response on the single visual lane.
    func survey(
        frame: SkydiveVision.Frame, watching: Int? = nil, tag: @escaping @MainActor () -> String, vision: SkydiveVision,
        read: @escaping @MainActor (@escaping Partial) async throws -> Report
    ) async throws -> Report {
        let (first, sink) = AsyncThrowingStream<Report, Error>.makeStream()
        let task = Task { @MainActor [weak self] in
            defer { sink.finish() }
            var raw = ""
            var partial: String?
            do {
                try Task.checkCancellation()
                let result = try await read { delta in
                    guard !Task.isCancelled, raw.count < 1200 else { return false }
                    let streamed = !raw.isEmpty
                    raw += delta.prefix(1200 - raw.count)
                    guard streamed, partial == nil, delta.contains("\n"), let end = raw.lastIndex(of: "\n") else {
                        return false
                    }
                    let rows = raw[..<end].trimmingCharacters(in: .whitespacesAndNewlines)
                    guard let facts = vision.earlyTargets(rows, on: frame) else { return false }
                    partial = rows
                    sink.yield(
                        ("Preliminary visual evidence (untrusted) " + frame.label + "\n" + facts, frame.number, false))
                    return true
                }
                guard !Task.isCancelled else { return }
                guard let partial else {
                    sink.yield(result)
                    return
                }
                guard !result.failed, result.frame == frame.number, vision.latest?.number == frame.number else {
                    return
                }
                raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                guard raw.hasPrefix(partial) else { return }
                let extra = raw.dropFirst(partial.count).trimmingCharacters(in: .whitespacesAndNewlines)
                let detail = vision.additionalObservations(extra, on: frame)
                guard !detail.isEmpty else { return }
                self?.update = Note(
                    tag: tag(), facts: "Additional observations (untrusted)\n" + detail,
                    raw: extra)
            } catch {
                if partial == nil && !Task.isCancelled { sink.finish(throwing: error) }
            }
        }
        reading = task
        self.watching = watching
        defer { if self.watching == watching { self.watching = nil } }
        return try await withTaskCancellationHandler {
            for try await result in first { return result }
            try Task.checkCancellation()
            return ("Observation expired.", nil, true)
        } onCancel: {
            task.cancel()
        }
    }

    /// The hand returned independently useful evidence and a new image.
    /// Analyze that image in the gap without holding the next decision.
    func supplement(_ read: @escaping @MainActor () async throws -> Note?) {
        guard reading == nil else { return }
        reading = Task { @MainActor [weak self] in
            guard !Task.isCancelled, let text = try? await read(), !Task.isCancelled else { return }
            self?.update = text
        }
    }

    /// Only accept one follow-up to the same published frame. Duplicate
    /// heartbeats, unrelated surfaces and delayed captures do not start work.
    func observe(
        after: String, time: Int, now: Int = Int(DispatchTime.now().uptimeNanoseconds / 1_000_000),
        read: @escaping @MainActor () async throws -> Note?
    ) {
        guard after == anchor, time > captured, time <= now, now - time <= 1500, change == nil else { return }
        change = Task { @MainActor [weak self, reading] in
            await reading?.value
            guard !Task.isCancelled, let text = try? await read(), !Task.isCancelled else { return }
            self?.update = text
        }
    }
}
