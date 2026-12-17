import AppKit
import Carbon.HIToolbox
import OpenHootConnectorContracts
import ScreenCaptureKit

/// One local stream for the active visual turn. The model receives bounded
/// observations. No sample queue, outstanding keystrokes or background recording.
@MainActor
final class VoiceWindowVideo: VoiceFrameObserver {
    @MainActor
    final class Capture {
        nonisolated let movie = WindowMotion()
        private var stream: SCStream?

        init(_ view: DesktopView) async throws {
            stream = try await movie.start(view)
        }

        func stop() {
            guard let stream else { return }
            self.stream = nil
            movie.discard()
            stream.stopCapture(completionHandler: { _ in })
        }
    }

    private var expected: String?
    private var waiting: (id: String, capture: Capture, view: DesktopView, control: ComputerUseControl)?
    private var watch: Task<Void, Never>?

    /// Only the foreground voice executor can keep a stream between calls.
    func expect(_ id: String?) {
        if id == nil || waiting?.id != id { reset() }
        expected = id
    }

    func reset() {
        watch?.cancel()
        watch = nil
        waiting?.capture.stop()
        waiting = nil
        expected = nil
    }

    static func open(_ view: DesktopView, through presence: ComputerUsePresence?) async throws -> Capture {
        if let capture = presence?.video.take(view.id) {
            VoiceDiagnostics.record("video_reuse")
            return capture
        }
        VoiceDiagnostics.record("video_start")
        return try await Capture(view)
    }

    private func take(_ id: String) -> Capture? {
        guard let current = waiting else { return nil }
        watch?.cancel()
        watch = nil
        waiting = nil
        guard current.id == id, expected == id, current.capture.movie.isLive else {
            current.capture.stop()
            return nil
        }
        current.capture.movie.beginObservation()
        return current.capture
    }

    func keep(_ capture: Capture, after id: String, for view: DesktopView, control: ComputerUseControl) -> Bool {
        guard expected == id, waiting == nil, !Task.isCancelled, view.steering != nil,
            Self.canObserve(view, control: control)
        else { return false }
        expected = nil
        waiting = (view.id, capture, view, control)
        // Only a bounded wait for the next decision. The input path still
        // validates the exact document, focus and signal before every key.
        watch = Task { [weak self] in
            let end = ContinuousClock.now + .seconds(6)
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard !Task.isCancelled, self?.waiting?.id == view.id else { return }
                if ContinuousClock.now >= end || !Self.canObserve(view, control: control) {
                    self?.reset()
                    return
                }
            }
        }
        return true
    }

    func changed(since view: LocalToolPicture.View) async -> Bool {
        guard let entry = waiting, entry.id == view.id, entry.view.window == view.window,
            let original = entry.view.signal, let area = entry.view.steeringRegion
        else { return false }
        var detector = VoiceSceneChange()
        var sampledAt: ContinuousClock.Instant?
        while !Task.isCancelled, waiting?.id == view.id {
            guard let current = entry.capture.movie.currentSignal else { return false }
            let changed =
                sampledAt == current.at
                ? detector.sustained()
                : detector.changed(from: original, to: current.signal, in: area)
            sampledAt = current.at
            if changed {
                return entry.capture.movie.isLive && Self.canObserve(entry.view, control: entry.control)
            }
            do { try await Task.sleep(for: .milliseconds(32)) } catch { return false }
        }
        return false
    }

    private static func canObserve(_ view: DesktopView, control: ComputerUseControl) -> Bool {
        guard RunningApps.isFrontmost(view.app.pid), !IsSecureEventInputEnabled(), WindowPictures.allowed,
            WindowPictures.frontWindow(of: view.app.pid, focusedFrame: view.frame) == view.window,
            (try? control.check(view.ticket)) != nil, (try? view.input.check(requireStillPointer: false)) != nil
        else { return false }
        return true
    }
}
