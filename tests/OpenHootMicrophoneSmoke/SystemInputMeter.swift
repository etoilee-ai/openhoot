import AVFoundation
import AudioToolbox
import Foundation
import OpenHootDesktop

/// Measures the default system input independently of OpenHoot's capture session and converter.
enum SystemInputMeter {
    static func check(_ device: AudioInputDevice, _ stage: String) async throws {
        typealias Failure = OpenHootMicrophoneSmoke.Failure
        func verifyDefault() throws {
            guard try AudioInputHardware.snapshot().selectedDevice(uid: "") == device else {
                throw Failure("The system input changed during the headset check.")
            }
        }
        func requireSuccess(_ status: OSStatus) throws {
            guard status == noErr else { throw Failure("Core Audio input meter failed (\(status)).") }
        }
        try verifyDefault()
        // The App's stop is asynchronous. Measure only after Core Audio confirms the previous
        // capture has released this input, so the meter cannot keep it open across gestures.
        var running: UInt32 = 1
        var state = AudioInputHardware.property(kAudioDevicePropertyDeviceIsRunningSomewhere)
        for _ in 0..<50 {
            var size = UInt32(MemoryLayout.size(ofValue: running))
            try requireSuccess(AudioObjectGetPropertyData(device.objectID, &state, 0, nil, &size, &running))
            if running == 0 { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard running == 0 else { throw Failure("The headset input remained in use \(stage).") }
        var queue: AudioQueueRef?
        try requireSuccess(
            AudioQueueNewInputWithDispatchQueue(
                &queue, Wire.format.streamDescription, 0, DispatchQueue(label: "openhoot.check.system-input")
            ) { queue, buffer, _, _, _ in
                // Core Audio meters the input. Return the buffer without reading or retaining its audio.
                AudioQueueEnqueueBuffer(queue, buffer, 0, nil)
            })
        guard let queue else { throw Failure("Core Audio did not open the system input.") }
        defer { AudioQueueDispose(queue, true) }
        var enabled: UInt32 = 1
        try requireSuccess(AudioQueueSetProperty(queue, kAudioQueueProperty_EnableLevelMetering, &enabled, 4))
        for _ in 0..<3 {
            var buffer: AudioQueueBufferRef?
            try requireSuccess(AudioQueueAllocateBuffer(queue, UInt32(Wire.frameBytes), &buffer))
            guard let buffer else { throw Failure("Core Audio did not allocate an input buffer.") }
            try requireSuccess(AudioQueueEnqueueBuffer(queue, buffer, 0, nil))
        }
        try requireSuccess(AudioQueueStart(queue, nil))
        var peak: Float = 0
        for _ in 0..<20 {
            try await Task.sleep(for: .milliseconds(100))
            var level = AudioQueueLevelMeterState()
            var size = UInt32(MemoryLayout.size(ofValue: level))
            try requireSuccess(AudioQueueGetProperty(queue, kAudioQueueProperty_CurrentLevelMeter, &level, &size))
            peak = max(peak, level.mPeakPower)
        }
        try verifyDefault()
        guard peak > 0 else { throw Failure("The system input was silent \(stage).") }
        print(String(format: "PASS system input %@: idle before measurement, peak %.1f dBFS", stage, 20 * log10(peak)))
    }
}
