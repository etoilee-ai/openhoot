@preconcurrency import AVFoundation
import Foundation

/// Records the selected input independently of the playback format, including when a headset
/// handles playback while another microphone supplies the samples.
final class CaptureSessionMicrophone: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate {
    private let session: AVCaptureSession
    private var selectedUID: String?
    private let output = AVCaptureAudioDataOutput()
    private let delivery = DispatchQueue(label: "openhoot.microphone.capture-session.pcm")
    private let converter: MicrophonePCMConverter
    private let onChunk: @Sendable (MicrophonePCMConverter.Chunk) -> Void
    private let onInputError: @Sendable () -> Void

    init(
        session: AVCaptureSession = AVCaptureSession(), boundary: AudioSampleBoundary,
        onChunk: @escaping @Sendable (MicrophonePCMConverter.Chunk) -> Void,
        onInputError: @escaping @Sendable () -> Void
    ) {
        self.session = session
        converter = MicrophonePCMConverter(boundary: boundary)
        self.onChunk = onChunk
        self.onInputError = onInputError
        super.init()
        NotificationCenter.default.addObserver(
            self, selector: #selector(sessionFailed(_:)),
            name: AVCaptureSession.runtimeErrorNotification, object: session)
    }

    @objc private func sessionFailed(_ notification: Notification) { onInputError() }

    func isHealthy(on device: AudioInputDevice) -> Bool {
        selectedUID == device.uid && session.isRunning
    }

    static func supportsInput(uid: String) -> Bool {
        AVCaptureDevice(uniqueID: uid)?.hasMediaType(.audio) == true
    }

    func start(deviceUID: String) throws -> AVAudioFormat {
        guard let device = AVCaptureDevice(uniqueID: deviceUID), device.hasMediaType(.audio) else {
            throw AudioInputError.disconnected
        }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input) else { throw AudioInputError.unavailable }
        session.addInput(input)
        guard session.canAddOutput(output) else { throw AudioInputError.unavailable }
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: delivery)
        session.startRunning()
        guard session.isRunning else { throw AudioInputError.unavailable }
        let format = AVAudioFormat(cmAudioFormatDescription: device.activeFormat.formatDescription)
        guard format.sampleRate.isFinite, format.sampleRate > 0, format.channelCount > 0 else {
            throw AudioInputError.unavailable
        }
        selectedUID = deviceUID
        return format
    }

    func stop() {
        NotificationCenter.default.removeObserver(
            self, name: AVCaptureSession.runtimeErrorNotification, object: session)
        output.setSampleBufferDelegate(nil, queue: nil)
        session.stopRunning()
        selectedUID = nil
    }

    func captureOutput(
        _ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        do {
            if let chunk = try Self.convert(
                sampleBuffer, clock: session.synchronizationClock, using: converter
            ) {
                onChunk(chunk)
            }
        } catch {
            onInputError()
        }
    }

    static func convert(
        _ samples: CMSampleBuffer, clock: (any CMSyncProtocol)?, using converter: MicrophonePCMConverter
    ) throws -> MicrophonePCMConverter.Chunk? {
        guard samples.numSamples > 0 else { return nil }
        guard let clock, samples.presentationTimeStamp.isNumeric, let description = samples.formatDescription,
            CMFormatDescriptionGetMediaSubType(description) == kAudioFormatLinearPCM
        else { throw AudioInputError.unavailable }
        let sampledAt = clock.convertTime(samples.presentationTimeStamp, to: CMClock.hostTimeClock)
        let format = AVAudioFormat(cmAudioFormatDescription: description)
        return try samples.withAudioBufferList(flags: .audioBufferListAssure16ByteAlignment) {
            buffers, _ in
            guard
                let pcm = AVAudioPCMBuffer(
                    pcmFormat: format, bufferListNoCopy: buffers.unsafePointer, deallocator: nil)
            else { throw AudioInputError.unavailable }
            return try converter.convert(pcm, sampledAt: sampledAt)
        }
    }
}
