@preconcurrency import AVFoundation
import Foundation

/// Only stopped, tap-free engines enter this slot on the microphone queue. Retaining one keeps
/// AVFAudio's format listeners alive across presses without keeping its input running.
final class StoppedMicrophoneEngine {
    private var stopped: (engine: AVAudioEngine, device: AudioInputDevice, format: AVAudioFormat)?
    private static let retirement = DispatchQueue(label: "openhoot.microphone.retirement")

    func store(_ engine: AVAudioEngine, device: AudioInputDevice, format: AVAudioFormat) {
        if let stopped { Self.retire(stopped.engine) }
        stopped = (engine, device, format)
    }

    func take(for device: AudioInputDevice, stillSelected: (AVAudioEngine) -> Bool) -> AVAudioEngine? {
        guard let stopped else { return nil }
        self.stopped = nil
        guard stopped.device.uid == device.uid, stopped.device.objectID == device.objectID,
            stillSelected(stopped.engine),
            stopped.engine.inputNode.inputFormat(forBus: 0) == stopped.format
        else {
            Self.retire(stopped.engine)
            return nil
        }
        return stopped.engine
    }

    /// Core Audio can still be delivering a Bluetooth format change after stop() returns.
    static func retire(_ engine: AVAudioEngine) {
        retirement.asyncAfter(deadline: .now() + 3) { withExtendedLifetime(engine) {} }
    }

    func discard() {
        if let stopped { Self.retire(stopped.engine) }
        stopped = nil
    }

    deinit { discard() }
}
