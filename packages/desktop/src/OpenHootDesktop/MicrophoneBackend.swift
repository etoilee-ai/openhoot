/// The active input on the microphone queue. Route retries and silence budgets apply to either backend.
enum MicrophoneBackend {
    case tap(TappedMicrophone)
    case captureSession(CaptureSessionMicrophone)

    /// A Bluetooth playback format change can also stop a tap on a separate microphone.
    /// A Core Audio-only input must still be opened by UID through its tap.
    static func prefersCaptureSession(
        for device: AudioInputDevice, outputTransport: String? = AudioInputHardware.defaultOutputTransport,
        supportsInput: (String) -> Bool = CaptureSessionMicrophone.supportsInput(uid:)
    ) -> Bool {
        device.transport == "bluetooth" || (outputTransport == "bluetooth" && supportsInput(device.uid))
    }

    func isHealthy(on device: AudioInputDevice) -> Bool {
        switch self {
        case .tap(let input): !Self.prefersCaptureSession(for: device) && input.isHealthy(on: device)
        case .captureSession(let input): input.isHealthy(on: device)
        }
    }

    func stop(reuse: Bool) {
        switch self {
        case .tap(let input): input.stop(reuse: reuse)
        case .captureSession(let input): input.stop()
        }
    }
}
