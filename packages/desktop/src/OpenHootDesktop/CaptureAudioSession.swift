import CoreMedia
import Foundation

/// A single authority for the physical source, shared by capture, shortcut practice and idle replies.
/// Reserve before awaiting permission so an older request cannot reopen or stop a newer recording.
@MainActor package final class AudioInputCoordinator {
    private enum Use { case capture, practice, reply }
    private struct Owner {
        let id = UUID()
        let use: Use
        var started = false
    }

    fileprivate let source: (any AudioSource)?
    private var owner: Owner?

    package init(_ source: (any AudioSource)?) { self.source = source }

    package var isPhysicalMicrophone: Bool { source is MicrophoneSource }
    package var transport: String? { (source as? MicrophoneSource)?.transport }

    package func capture(frameDuration: AudioFrameDuration = .standard) -> CaptureAudioSession {
        acquire(.capture, frameDuration: frameDuration)
    }

    package func practice() -> CaptureAudioSession? {
        guard source != nil, owner?.use != .capture else { return nil }
        return acquire(.practice)
    }

    package func idleReply() -> CaptureAudioSession? {
        guard source != nil, owner == nil else { return nil }
        return acquire(.reply)
    }

    private func acquire(_ use: Use, frameDuration: AudioFrameDuration = .standard) -> CaptureAudioSession {
        if let owner { release(owner.id) }
        let next = Owner(use: use)
        owner = next
        return CaptureAudioSession(input: self, id: next.id, frameDuration: frameDuration)
    }

    fileprivate func owns(_ id: UUID) -> Bool { owner?.id == id }
    fileprivate func running(_ id: UUID) -> Bool { owns(id) && owner?.started == true }

    fileprivate func start(
        _ id: UUID, boundary: AudioSampleBoundary, meter: LevelMeter,
        onFrame: @escaping @Sendable (SampledAudioFrame) -> Void,
        onFailure: @escaping @Sendable (AudioSourceError) -> Void
    ) throws(AudioSourceError) {
        guard owns(id), owner?.started == false else { return }
        owner?.started = true
        do {
            try source?.start(boundary: boundary, onFrame: onFrame, onFailure: onFailure, meter: meter)
        } catch {
            release(id)
            throw AudioSourceError(error)
        }
    }

    fileprivate func release(_ id: UUID) {
        guard let previous = owner, previous.id == id else { return }
        owner = nil
        if previous.started { source?.stop() }
    }
}

/// One reservation can serve successive core captures. Each listener starts a new segment on the
/// hardware timeline, even if the old consumer still has samples in flight.
@MainActor package final class CaptureAudioSession {
    private let input: AudioInputCoordinator
    private let id: UUID
    private let boundary: AudioSampleBoundary
    private var forwardFrom: CMTime?
    private var forward: ((SampledAudioFrame) -> Void)?
    private var failure: ((AudioSourceError) -> Void)?
    private var pendingFailure: AudioSourceError?

    fileprivate init(input: AudioInputCoordinator, id: UUID, frameDuration: AudioFrameDuration) {
        self.input = input
        self.id = id
        self.boundary = AudioSampleBoundary(frameDuration: frameDuration)
    }

    package var isCurrent: Bool { input.owns(id) }
    package var running: Bool { input.running(id) }
    package var needsPermissionPrompt: Bool { input.source?.needsPermissionPrompt ?? false }

    package func authorize() async -> Bool {
        guard isCurrent else { return false }
        return await input.source?.authorize() ?? true
    }

    package func suspendFrames() {
        forwardFrom = nil
        failure = nil
    }

    package func listen(
        meter: LevelMeter, onFrame: @escaping (SampledAudioFrame) -> Void,
        onFailure: @escaping (AudioSourceError) -> Void
    ) throws(AudioSourceError) {
        guard isCurrent else { return }
        forward = onFrame
        failure = onFailure
        forwardFrom = boundary.advance()
        if let pendingFailure {
            self.pendingFailure = nil
            onFailure(pendingFailure)
            return
        }
        guard !running else { return }
        try input.start(
            id, boundary: boundary, meter: meter,
            onFrame: { [weak self] frame in
                DispatchQueue.main.async {
                    guard let self, self.isCurrent, let since = self.forwardFrom,
                        frame.segmentStart == since, frame.sampledAt >= since
                    else { return }
                    self.forward?(frame)
                }
            },
            onFailure: { [weak self] problem in
                DispatchQueue.main.async {
                    guard let self, self.running else { return }
                    if let failure = self.failure {
                        failure(problem)
                    } else {
                        // The old consumer has gone and the new one has not armed its callbacks yet.
                        self.pendingFailure = problem
                    }
                }
            })
    }

    package func stop() {
        forwardFrom = nil
        forward = nil
        failure = nil
        pendingFailure = nil
        input.release(id)
    }
}
