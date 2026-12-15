import AVFoundation
import AppKit
import ApplicationServices
import Observation
import OpenHootInterface

/// macOS access for local dictation and optional system audio.
package enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case microphone
    case accessibility
    case screenRecording = "screen_recording"

    package var id: Self { self }

    package static let required: [PermissionKind] = [.microphone, .accessibility]

    package var settingsURL: URL {
        let anchor =
            switch self {
            case .microphone: "Privacy_Microphone"
            case .accessibility: "Privacy_Accessibility"
            case .screenRecording: "Privacy_ScreenCapture"
            }
        return URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)")!
    }
}

package enum PermissionStatus: Equatable, Sendable {
    case notAsked
    case granted
    case denied
    /// A system prompt or an access check is still in progress.
    case asking
    /// System Settings was opened for a switch the person has not turned on yet.
    case waiting

    /// What a refresh that read `read` leaves: a prompt or a System Settings visit in progress keeps
    /// its state until the permission is granted; the request that started it reads the answer.
    package static func refreshed(_ current: PermissionStatus, read: PermissionStatus)
        -> PermissionStatus
    {
        (current == .asking || current == .waiting) && read != .granted ? current : read
    }
}

@MainActor @Observable
package final class SystemPermissions {
    package private(set) var statuses: [PermissionKind: PermissionStatus] = [:]
    /// Turned on in System Settings but not seen by this process until OpenHoot reopens: macOS gives
    /// a screen recording grant only to a new launch (`PermissionProbe`).
    package private(set) var awaitingReopen: Set<PermissionKind> = []
    /// Every status was read once; before that they all say not asked.
    package private(set) var known = false
    package private(set) var screenRecordingRepairFailure: ScreenRecordingRepair.Failure?
    /// The person answered a macOS prompt: permission, `granted` / `denied`, and where
    /// it was asked (`onboarding`, `settings`). A visit to System Settings is not an answer.
    @ObservationIgnored package var onResolved: ((PermissionKind, String, String) -> Void)?
    /// System Settings was opened for this permission's switch.
    @ObservationIgnored package var onSettingsOpened: ((PermissionKind) -> Void)?
    /// Whether a new launch of OpenHoot has screen recording; nil when it cannot tell.
    @ObservationIgnored private let screenRecordingInNewLaunch: @Sendable () -> Bool?
    @ObservationIgnored private let openURL: (URL) -> Bool
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    package init(
        openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
        screenRecordingInNewLaunch: @escaping @Sendable () -> Bool? = {
            PermissionProbe.screenRecordingInNewLaunch()
        }
    ) {
        self.openURL = openURL
        self.screenRecordingInNewLaunch = screenRecordingInNewLaunch
        for kind in PermissionKind.allCases { statuses[kind] = .notAsked }
        refresh(checkForReopen: false)
    }

    package func status(_ kind: PermissionKind) -> PermissionStatus {
        statuses[kind] ?? .notAsked
    }

    /// A switch can be changed directly in System Settings without starting a request in OpenHoot.
    /// Limit new-launch probes to the visible permission controls and pending screen recording visits.
    @discardableResult
    package func refresh(checkForReopen: Bool = true) -> Task<Void, Never> {
        refreshTask?.cancel()
        let task = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let snapshot = await Task.detached(priority: .userInitiated) { Self.read() }.value
            guard let self, !Task.isCancelled else { return }
            for (kind, status) in snapshot {
                self.statuses[kind] = PermissionStatus.refreshed(self.status(kind), read: status)
            }
            self.known = true
            let current = self.status(.screenRecording)
            if current == .granted {
                self.awaitingReopen.remove(.screenRecording)
                self.screenRecordingRepairFailure = nil
            } else if current != .asking
                && (checkForReopen || (current == .waiting && !self.awaitingReopen.contains(.screenRecording)))
            {
                let probe = self.screenRecordingInNewLaunch
                let granted = await Task.detached(priority: .userInitiated) { probe() }.value
                guard !Task.isCancelled else { return }
                self.applyScreenRecordingProbe(granted)
            }
        }
        refreshTask = task
        return task
    }

    func applyScreenRecordingProbe(_ granted: Bool?) {
        guard let granted, status(.screenRecording) != .granted, status(.screenRecording) != .asking else { return }
        if granted {
            statuses[.screenRecording] = .waiting
            awaitingReopen.insert(.screenRecording)
            screenRecordingRepairFailure = nil
        } else {
            awaitingReopen.remove(.screenRecording)
            if screenRecordingRepairFailure == .unavailable { screenRecordingRepairFailure = nil }
        }
    }

    /// Called only after the person has confirmed the reset in the permission row. Recheck the
    /// running and freshly launched App first, in case the switch changed during confirmation.
    package func repairScreenRecording() async {
        guard status(.screenRecording) == .waiting, !awaitingReopen.contains(.screenRecording) else { return }
        refreshTask?.cancel()
        statuses[.screenRecording] = .asking
        screenRecordingRepairFailure = nil
        let probe = screenRecordingInNewLaunch
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try ScreenRecordingRepair.perform(newLaunch: probe)
            }.value
            switch result {
            case .granted: statuses[.screenRecording] = .granted
            case .reopen:
                statuses[.screenRecording] = .waiting
                applyScreenRecordingProbe(true)
            case .request:
                // The macOS prompt has its own Open System Settings button. Wait for the switch.
                if status(.screenRecording) != .granted { statuses[.screenRecording] = .waiting }
                await refresh().value
            }
        } catch {
            applyScreenRecordingRepairFailure(error as? ScreenRecordingRepair.Failure ?? .resetFailed)
        }
    }

    func applyScreenRecordingRepairFailure(_ failure: ScreenRecordingRepair.Failure) {
        statuses[.screenRecording] = .waiting
        screenRecordingRepairFailure = failure
    }

    /// A native prompt can still be visible when its call returns. Use only the guided Settings
    /// visit for ordinary access and reserve the prompt for an explicitly confirmed repair.
    private func openScreenRecordingSettingsIfNeeded(shouldOpenSettings: () -> Bool) async {
        refreshTask?.cancel()
        statuses[.screenRecording] = .asking
        let probe = screenRecordingInNewLaunch
        let result = await Task.detached(priority: .userInitiated) {
            if WindowPictures.allowed { return PermissionStatus.granted }
            return probe() == true ? .waiting : .notAsked
        }.value
        // The person can leave practice while macOS is processing the request.
        applyScreenRecordingResult(result, shouldOpenSettings: shouldOpenSettings())
    }

    func applyScreenRecordingResult(_ result: PermissionStatus, shouldOpenSettings: Bool) {
        if status(.screenRecording) == .granted { return }
        statuses[.screenRecording] = result
        switch result {
        case .granted: awaitingReopen.remove(.screenRecording)
        case .waiting: applyScreenRecordingProbe(true)
        default: if shouldOpenSettings { openSettings(.screenRecording) }
        }
    }

    /// Quits and opens OpenHoot again, for a grant only a new launch gets. The quit goes through
    /// `NSApplication.terminate`, so the core stops as on any quit.
    package func reopen() {
        // Only test hosts and `swift run` have no App bundle to open again; they keep running.
        guard (try? AppRelaunch.schedule()) != nil else { return }
        NSApp.terminate(nil)
    }

    /// The microphone has an inline consent prompt. The other switches live in System Settings.
    package func request(
        _ kind: PermissionKind, surface: String = "settings", shouldOpenSettings: () -> Bool = { true }
    ) async {
        guard status(kind) != .asking, status(kind) != .waiting, status(kind) != .granted else { return }
        var openedSettings = false
        switch kind {
        case .microphone:
            if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                statuses[kind] = .asking
                _ = await AVCaptureDevice.requestAccess(for: .audio)
            } else {
                openSettings(kind)
                openedSettings = true
            }
        case .accessibility:
            if AXIsProcessTrusted() {
                statuses[kind] = .granted
                return
            }
            guard shouldOpenSettings() else { return }
            openSettings(kind)
            openedSettings = true
        case .screenRecording:
            await openScreenRecordingSettingsIfNeeded(shouldOpenSettings: shouldOpenSettings)
            return
        }
        let snapshot = await Task.detached { Self.read() }
            .value
        let next = snapshot[kind] ?? .notAsked
        // A switch turned on in System Settings arrives later; activation refreshes it.
        statuses[kind] = openedSettings && next != .granted ? .waiting : next
        if !openedSettings, let result = Self.answer(next) { onResolved?(kind, result, surface) }
    }

    /// The prompt answer a status records, or nil when nothing was answered.
    package nonisolated static func answer(_ status: PermissionStatus) -> String? {
        switch status {
        case .granted: "granted"
        case .denied: "denied"
        default: nil
        }
    }

    package func openSettings(_ kind: PermissionKind) {
        statuses[kind] = .waiting
        if openURL(kind.settingsURL) { onSettingsOpened?(kind) }
    }

    // MARK: Reading

    private nonisolated static func read()
        -> [PermissionKind: PermissionStatus]
    {
        var result: [PermissionKind: PermissionStatus] = [:]
        result[.microphone] =
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: .granted
            case .notDetermined: .notAsked
            default: .denied
            }
        result[.accessibility] = AXIsProcessTrusted() ? .granted : .notAsked
        // macOS applies a new grant when OpenHoot reopens; until then this still reads not granted.
        result[.screenRecording] = WindowPictures.allowed ? .granted : .notAsked
        return result
    }
}
