import AVFoundation
import AppKit
import Foundation
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import OpenHootViews

/// Manual physical-input acceptance: no core, network, recording files or personal preferences.
@main
struct OpenHootMicrophoneSmoke {
    @MainActor static func main() async {
        guard CommandLine.arguments.contains("--capture") else {
            print("Opt-in only: pass --capture to check the physical microphone locally.")
            return
        }
        do {
            try await check()
            print("Microphone check completed.")
        } catch {
            FileHandle.standardError.write(Data("Microphone check failed: \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    @MainActor private static func check() async throws {
        guard await AVCaptureDevice.requestAccess(for: .audio) else {
            throw Failure("Microphone permission was not granted.")
        }
        let hardware = AudioInputHardware.snapshot()
        let sounds = Sounds()
        if CommandLine.arguments.contains("--headset") || CommandLine.arguments.contains("--expect-silence") {
            let device = try hardware.selectedDevice(uid: "")
            guard device.transport == "bluetooth" else {
                throw Failure("Select the Bluetooth headset as the system input.")
            }
            let source = MicrophoneSource(selectedDeviceUID: { "" })
            let input = AudioInputCoordinator(source)
            let delivery = Delivery(source)
            if CommandLine.arguments.contains("--expect-silence") {
                let result = try await capture(input, delivery, sounds, doubleTap: false, expectSilence: true)
                print("PASS silent headset: \(result)")
                return
            }
            try await SystemInputMeter.check(device, "before single tap")
            let single = try await capture(input, delivery, sounds, doubleTap: false)
            print("PASS single tap: \(single)")
            try await SystemInputMeter.check(device, "after single tap / before double taps")
            for round in 1...50 {
                let result = try await capture(input, delivery, sounds, doubleTap: true, requiredFrames: 10)
                print("PASS double tap \(round): \(result)")
            }
            try await SystemInputMeter.check(device, "after 50 double taps")
            return
        }
        let selections: [String]
        if CommandLine.arguments.contains("--built-in") {
            guard let device = hardware.devices.first(where: { $0.transport == "built_in" }) else {
                throw Failure("This Mac has no built-in microphone.")
            }
            selections = [device.uid]
        } else {
            selections = ["", try hardware.selectedDevice(uid: "").uid]
        }
        for selection in selections {
            let source = MicrophoneSource(selectedDeviceUID: { selection })
            let input = AudioInputCoordinator(source)
            let delivery = Delivery(source)
            for round in 1...3 {
                // Allow Bluetooth to return to stereo before a cold start. The last start is warm.
                if round != 3 { try await Task.sleep(for: .seconds(2)) }
                let result = try await capture(input, delivery, sounds, doubleTap: round != 1)
                print("PASS \(selection.isEmpty ? "default" : "selected") round \(round): \(result)")
            }
        }
    }

    @MainActor private static func capture(
        _ input: AudioInputCoordinator, _ delivery: Delivery, _ sounds: Sounds,
        doubleTap: Bool, requiredFrames: Int = 50, expectSilence: Bool = false
    ) async throws -> String {
        var shortcut = ShortcutGesture()
        let session = input.capture()
        let meter = LevelMeter()
        var overlay: ActivityOverlayModel?
        var settingsPage: SettingsPage?
        if expectSilence {
            guard let screen = NSScreen.main else { throw Failure("The island check needs a display.") }
            overlay = ActivityOverlayModel(geometry: .of(screen, forcePill: true))
        }
        delivery.reset()
        let startedAt = ProcessInfo.processInfo.systemUptime
        defer { session.stop() }
        func listen() throws {
            try session.listen(
                meter: meter, onFrame: { frame in delivery.receive(frame.bytes) },
                onFailure: { problem in
                    if let overlay {
                        let action = SettingsPage.microphoneRecoveryAction(for: problem.reason) { settingsPage = $0 }
                        overlay.report(problem: problem.message, action: action)
                    }
                    delivery.fail(problem)
                })
        }
        // Exercise the App's gesture and audio handoff in-process, without posting global keys.
        guard shortcut.use(.down(second: false), listening: nil, trigger: .shared) == .startOpenHootInput
        else { throw Failure("The first press did not start dictation.") }
        sounds.play(.inputStart)
        try listen()
        _ = shortcut.use(.up(long: false, alone: true), listening: .openHootInput, trigger: .shared)
        if doubleTap {
            try await Task.sleep(for: .milliseconds(140))
            guard
                shortcut.use(.down(second: true), listening: .openHootInput, trigger: .shared) == .upgradeToOpenHootTask
            else { throw Failure("The second press did not upgrade dictation.") }
            session.suspendFrames()
            try listen()
            sounds.play(.taskFromInput)
            _ = shortcut.use(.up(long: false, alone: true), listening: .openHootTask, trigger: .shared)
        }
        while ProcessInfo.processInfo.systemUptime - startedAt < 10 && delivery.failure == nil {
            if !expectSilence, delivery.frames >= requiredFrames, delivery.heardSignal { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        if expectSilence {
            let elapsed = (delivery.failedAt ?? ProcessInfo.processInfo.systemUptime) - startedAt
            let result = String(
                format: "%.3f s, %d frames, rebuild count %d", elapsed, delivery.frames, delivery.rebuilds)
            guard let failure = delivery.failure, failure.reason == .silent, !delivery.heardSignal,
                delivery.rebuilds == 1, (2...4).contains(elapsed)
            else {
                throw Failure("\(delivery.failure?.message.english ?? "Missing silent-microphone warning") (\(result))")
            }
            let label = AppText("麦克风设置", "Microphone Settings").text
            guard let overlay, overlay.showsRows,
                overlay.rows == [.problem(failure.message.text, action: label)]
            else { throw Failure("The island did not present the microphone warning and its settings action.") }
            overlay.pointer(inside: true)
            overlay.click()
            guard settingsPage == .main else { throw Failure("The island action did not select microphone settings.") }
            return "\(failure.message.english) (\(result)), settings action selected the main settings page"
        }
        let listening: ShortcutGesture.Listening = doubleTap ? .openHootTask : .openHootInput
        _ = shortcut.use(.down(second: false), listening: listening, trigger: .shared)
        let stop: ShortcutGesture.Use = doubleTap ? .endVoiceSession : .finish
        guard shortcut.use(.up(long: false, alone: true), listening: listening, trigger: .shared) == stop
        else { throw Failure("The final press did not finish capture.") }
        sounds.play(.end)
        return try delivery.verify(requiredFrames)
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    @MainActor final class Delivery {
        private(set) var frames = 0
        private(set) var heardSignal = false
        private(set) var failure: AudioSourceError?
        private(set) var failedAt: TimeInterval?
        private(set) var rebuilds = 0

        init(_ source: MicrophoneSource) {
            source.onAudioEvent = { [weak self] event in
                if event == .engineRebuilt { DispatchQueue.main.async { self?.rebuilds += 1 } }
            }
        }

        func reset() {
            frames = 0
            heardSignal = false
            failure = nil
            failedAt = nil
            rebuilds = 0
        }

        func receive(_ frame: Data) {
            if frame.count != 3_200 { fail(AudioSourceError(message: "Invalid PCM frame length.")) }
            frames += 1
            if !heardSignal { heardSignal = frame.contains(where: { $0 != 0 }) }
        }

        func fail(_ problem: AudioSourceError) {
            failure = problem
            failedAt = ProcessInfo.processInfo.systemUptime
        }

        func verify(_ requiredFrames: Int) throws -> String {
            if let failure { throw Failure("\(failure.message.english) (\(frames) frames, \(rebuilds) rebuilds)") }
            guard frames >= requiredFrames else { throw Failure("Only \(frames) PCM frames within 10 seconds.") }
            guard heardSignal else { throw Failure("The microphone delivered only digital silence.") }
            return "\(frames) × 100 ms PCM frames with signal, \(rebuilds) rebuilds"
        }
    }
}
