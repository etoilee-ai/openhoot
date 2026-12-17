import Foundation
import ImageIO
import OpenHootContracts

/// Local metadata travels with the request task, not in the model's output.
/// A scene is evidence only. It cannot grant an AX reference or a click target.
@MainActor
package final class VoiceSceneFeed {
    struct Frame {
        let sequence: UInt64
        let time: Date
        let pid: pid_t
        let windowID: UInt32?
        let bundle: String?
        let jpeg: Data

        func fresh(at now: Date) -> Bool {
            (-0.05...0.35).contains(now.timeIntervalSince(time))
        }
    }

    struct Changed: Error {
        let resumeAt: ContinuousClock.Instant
    }
    private struct Observation {
        let id: UUID
        let address: VoiceTurnAddress
        let pid: pid_t
        let baseline: Frame?
        let group: VoiceLineTurn
        let eligible: @MainActor (VoiceTurnAddress) -> Bool
        var candidate: Data?
    }

    package private(set) var running = false
    package private(set) var epoch = UUID()
    package private(set) var requested = false
    package var awaitingStability: Bool { observation?.candidate != nil }
    private var replacements: [ContinuousClock.Instant] = []
    private(set) var latest: Frame?
    private var pid: pid_t?
    private var foreground: (@MainActor () -> pid_t?)?
    private var sequence: UInt64 = 0
    private var observation: Observation?
    private var comparison: Task<Void, Never>?

    package func start(foreground: (@MainActor () -> pid_t?)? = nil) {
        stop()
        self.foreground = foreground
        running = true
    }

    package func stop() {
        running = false
        foreground = nil
        pid = nil
        reset()
    }

    /// Invalidate in-flight screenshots on a new utterance, native action or focus change.
    func reset() {
        epoch = UUID()
        replacements.removeAll()
        requested = running
        latest = nil
        unwatch()
    }

    @discardableResult
    package func focus(_ current: pid_t?) -> Bool {
        guard running, pid != current else { return false }
        // A new foreground app can invalidate a text answer as well as a click.
        // Do not leave the old wire unobserved while the new app is sampled.
        if let watch = observation, !watch.group.started, watch.group.valid, watch.eligible(watch.address) {
            watch.group.retire(Changed(resumeAt: .now))
        }
        pid = current
        reset()
        return true
    }

    func missing() {
        latest = nil
        requested = false
        comparison?.cancel()
        comparison = nil
        observation?.candidate = nil
    }

    /// Do not block transcription on an AX timeout. A later sample can replace
    /// the image-less decision while the first command is still in flight.
    func checkpoint(wait: Duration = .milliseconds(150)) async throws -> Frame? {
        guard running else { return nil }
        if let latest, latest.fresh(at: Date()), foreground == nil || foreground?() == pid { return latest }
        requested = true
        let until = ContinuousClock.now + wait
        while running && requested && .now < until {
            try await Task.sleep(for: .milliseconds(10))
        }
        try Task.checkCancellation()
        if let foreground, foreground() != pid { return nil }
        guard let latest, latest.fresh(at: Date()) else { return nil }
        return latest
    }

    func unwatch() {
        comparison?.cancel()
        comparison = nil
        observation = nil
    }

    /// A native full-window result can carry its own pixel baseline. Crops,
    /// unbound images and unrelated AX-only results are never interchangeable.
    func watch(
        _ group: VoiceLineTurn, address: VoiceTurnAddress, request: VoiceModelRequest, source: Frame?,
        eligible: @escaping @MainActor (VoiceTurnAddress) -> Bool
    ) {
        let baseline: Frame?
        switch request.input.last {
        case .screen(_, let images):
            guard let source, images.last == source.jpeg else { return }
            baseline = source
        case .words:
            guard source == nil else { return }
            baseline = nil
        case .result(_, _, let pictures) where pictures.isEmpty:
            guard source == nil, request.currentControlIDs.isEmpty else { return }
            baseline = nil
        case .result:
            guard let picture = request.surface, let view = picture.view,
                let window = view.window, window != 0,
                let pid, picture.mimeType == "image/jpeg"
            else { return }
            baseline = Frame(
                sequence: sequence, time: Date(), pid: pid, windowID: window, bundle: view.app, jpeg: picture.data)
        default: return
        }
        watch(group, address: address, baseline: baseline, eligible: eligible)
    }

    /// One waiting request, one writer. A first line claimed by the executor
    /// closes this window, even when the model still has more lines to emit.
    func watch(
        _ group: VoiceLineTurn, address: VoiceTurnAddress, baseline: Frame?,
        eligible: @escaping @MainActor (VoiceTurnAddress) -> Bool
    ) {
        unwatch()
        guard running, let pid, baseline == nil || baseline?.pid == pid else { return }
        observation = Observation(
            id: UUID(), address: address, pid: pid, baseline: baseline, group: group, eligible: eligible)
        if let latest { consider(latest) }
    }

    func append(
        pid: pid_t, window: TaskScreenReader.SampleWindow?, screen: TaskScreen, image: Data?, time: Date
    ) {
        guard running, self.pid == pid, window == nil || window?.pid == pid, let image,
            screen.image == nil, AppMessage.validSteerImage(image), time >= (latest?.time ?? .distantPast)
        else { return }
        sequence &+= 1
        let frame = Frame(
            sequence: sequence, time: time, pid: pid, windowID: window?.id, bundle: screen.bundleID, jpeg: image)
        latest = frame
        requested = false
        consider(frame)
    }

    private func consider(_ frame: Frame) {
        guard let watch = observation, watch.pid == frame.pid, !watch.group.started, watch.group.valid,
            frame.fresh(at: Date()), watch.eligible(watch.address)
        else { return }
        guard let before = watch.baseline else { return replace(watch, frame: frame) }
        guard frame.sequence > before.sequence, frame.bundle == before.bundle else { return }
        if let a = before.windowID, let b = frame.windowID, a != b {
            return replace(watch, frame: frame)
        }
        guard frame.jpeg != before.jpeg else {
            observation?.candidate = nil
            return
        }
        // Decode away from the main thread. Require two samples after a broad
        // transition so a transient animation does not keep restarting the model.
        comparison?.cancel()
        comparison = Task { [weak self] in
            let changed = await Task.detached(priority: .utility) {
                Self.transition(from: before.jpeg, to: frame.jpeg, previous: watch.candidate)
            }.value
            guard !Task.isCancelled, let self, self.observation?.id == watch.id,
                self.latest?.sequence == frame.sequence
            else { return }
            self.observation?.candidate = changed.major ? frame.jpeg : nil
            if changed.stable { self.replace(watch, frame: frame) }
        }
    }

    private func replace(_ watch: Observation, frame: Frame) {
        if let foreground, foreground() != watch.pid { return }
        guard observation?.id == watch.id, watch.eligible(watch.address), !watch.group.started, watch.group.valid,
            frame.fresh(at: Date())
        else { return }
        // Coalesce sustained animation instead of building up an unbounded
        // queue. A busy scene must settle before restarting another send.
        let now = ContinuousClock.now
        replacements.removeAll { now - $0 > .seconds(2) }
        let resumeAt =
            replacements.count >= 3
            ? max(now, (replacements.last ?? now) + .milliseconds(420)) : now
        replacements.append(resumeAt)
        unwatch()
        // Revoke first. Only the next send can be delayed, never revocation.
        watch.group.retire(Changed(resumeAt: resumeAt))
    }

    nonisolated static func transition(from a: Data, to b: Data, previous: Data?) -> (major: Bool, stable: Bool) {
        func signal(_ data: Data) -> WindowSignal? {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                let image = CGImageSourceCreateThumbnailAtIndex(
                    source, 0,
                    [
                        kCGImageSourceCreateThumbnailFromImageAlways: true,
                        kCGImageSourceThumbnailMaxPixelSize: 256,
                    ] as CFDictionary)
            else { return nil }
            return WindowSignal(image)
        }
        guard let before = signal(a), let now = signal(b),
            now.differs(from: before),
            !now.stableCanvas(comparedTo: before) || now.hasChangedPanel(from: before)
        else { return (false, false) }
        guard let previous else { return (true, false) }
        if previous == b { return (true, true) }
        guard let prior = signal(previous) else { return (true, false) }
        return (
            true,
            !now.differs(from: prior) || (now.stableCanvas(comparedTo: prior) && !now.hasChangedPanel(from: prior))
        )
    }
}
