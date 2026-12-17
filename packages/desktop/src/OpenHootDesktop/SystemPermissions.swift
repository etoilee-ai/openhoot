import AVFoundation
import AppKit
import ApplicationServices
import Observation
import OpenHootInterface

/// macOS access for dictation and Voice Assistant.
package enum PermissionKind: String, CaseIterable, Identifiable, Sendable {
    case microphone
    case accessibility
    case screenRecording = "screen_recording"

    package var id: Self { self }

    package static let requiredForDictation: [PermissionKind] = [.microphone, .accessibility]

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
    /// Opening Settings again or dropping the app starts a fresh, bounded polling interval.
    package private(set) var settingsVisit = 0
    package private(set) var reopenFailed = false
    package private(set) var screenRecordingRepairFailure: ScreenRecordingRepair.Failure?
    /// The person answered a macOS prompt: permission, `granted` / `denied`, and where
    /// it was asked (`onboarding`, `settings`). A visit to System Settings is not an answer.
    @ObservationIgnored package var onResolved: ((PermissionKind, String, String) -> Void)?
    /// System Settings was opened for this permission's switch.
    @ObservationIgnored package var onSettingsOpened: ((PermissionKind) -> Void)?
    /// Whether a new launch of OpenHoot has screen recording; nil when it cannot tell.
    @ObservationIgnored private let screenRecordingInNewLaunch: @Sendable () -> Bool?
    @ObservationIgnored private let readStatuses: @Sendable () -> [PermissionKind: PermissionStatus]
    @ObservationIgnored private let openURL: (URL) -> Bool
    @ObservationIgnored private let readFullDiskAccess: @Sendable () -> PermissionProbe.DiskAccess
    @ObservationIgnored private let requestMicrophone: @MainActor () async -> Bool
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    package init(
        openURL: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) },
        readFullDiskAccess: @escaping @Sendable () -> PermissionProbe.DiskAccess = PermissionProbe.fullDiskAccess,
        screenRecordingInNewLaunch: @escaping @Sendable () -> Bool? = {
            PermissionProbe.screenRecordingInNewLaunch()
        },
        requestMicrophone: @escaping @MainActor () async -> Bool = { await AVCaptureDevice.requestAccess(for: .audio) },
        readStatuses: @escaping @Sendable () -> [PermissionKind: PermissionStatus] = SystemPermissions.read
    ) {
        self.readStatuses = readStatuses
        self.requestMicrophone = requestMicrophone
        self.openURL = openURL
        self.readFullDiskAccess = readFullDiskAccess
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
        let task = Task { [weak self, readStatuses] in
            guard !Task.isCancelled else { return }
            let snapshot = await Task.detached(priority: .userInitiated, operation: readStatuses).value
            guard let self, !Task.isCancelled else { return }
            for (kind, status) in snapshot {
                self.statuses[kind] = PermissionStatus.refreshed(self.status(kind), read: status)
            }
            self.known = true
            let current = self.status(.screenRecording)
            if current == .granted {
                self.reopenFailed = false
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

    /// Activation can supersede the read started by Continue or a completed sign-in.
    /// Start only one read, then follow any replacements already requested by the app.
    package func refreshForValidation() async -> Bool {
        var read = refresh(checkForReopen: false)
        await read.value
        while !Task.isCancelled, let replacement = refreshTask, replacement != read {
            read = replacement
            await read.value
        }
        // A permission request can cancel the read without replacing it.
        return !Task.isCancelled && !read.isCancelled
    }

    func applyScreenRecordingProbe(_ granted: Bool?) {
        guard let granted, status(.screenRecording) != .granted, status(.screenRecording) != .asking else { return }
        if granted {
            statuses[.screenRecording] = .waiting
            awaitingReopen.insert(.screenRecording)
            screenRecordingRepairFailure = nil
        } else {
            reopenFailed = false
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
        let result = await Task.detached(priority: .userInitiated) { [readStatuses] in
            if readStatuses()[.screenRecording] == .granted { return PermissionStatus.granted }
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
        do {
            try AppRelaunch.schedule()
            NSApp.terminate(nil)
        } catch {
            reopenFailed = true
        }
    }

    /// The microphone has an inline consent prompt. The other switches live in System Settings.
    package func request(
        _ kind: PermissionKind, surface: String = "settings", retryWaiting: Bool = false,
        shouldOpenSettings: () -> Bool = { true }
    ) async {
        let previous = status(kind)
        guard previous != .asking, previous != .granted, !awaitingReopen.contains(kind),
            previous != .waiting || retryWaiting
        else { return }
        if kind == .screenRecording {
            await openScreenRecordingSettingsIfNeeded(shouldOpenSettings: shouldOpenSettings)
            return
        }
        // Refresh just before the request. A shortcut may arrive before the window has refreshed.
        statuses[kind] = .asking
        let current = await Task.detached(priority: .userInitiated, operation: readStatuses).value[kind] ?? previous
        guard status(kind) == .asking else { return }
        statuses[kind] = current
        guard current != .granted, shouldOpenSettings() else { return }
        if kind == .microphone, current == .notAsked {
            statuses[kind] = .asking
            let answer = await requestMicrophone()
            let next: PermissionStatus = answer ? .granted : .denied
            statuses[kind] = next
            if let result = Self.answer(next) { onResolved?(kind, result, surface) }
        } else {
            openSettings(kind)
        }
    }

    /// The prompt answer a status records, or nil when nothing was answered.
    package nonisolated static func answer(_ status: PermissionStatus) -> String? {
        switch status {
        case .granted: "granted"
        case .denied: "denied"
        default: nil
        }
    }

    @discardableResult
    package func openSettings(_ kind: PermissionKind) -> Bool {
        guard openURL(kind.settingsURL) else { return false }
        statuses[kind] = .waiting
        settingsVisit += 1
        onSettingsOpened?(kind)
        return true
    }

    /// macOS manages Full Disk Access. Opening its pane tells us nothing about the grant.
    package func openFullDiskAccessSettings() -> Bool {
        openURL(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!)
    }

    /// Only Skydive's visible permissions row requests this. Keep it out of startup and onboarding.
    package func fullDiskAccess() async -> PermissionProbe.DiskAccess {
        await Task.detached(priority: .userInitiated, operation: readFullDiskAccess).value
    }

    package func refreshAfterDrag() {
        settingsVisit += 1
        refresh(checkForReopen: false)
    }

    // MARK: Reading

    package nonisolated static var microphoneStatus: PermissionStatus {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    package nonisolated static func read()
        -> [PermissionKind: PermissionStatus]
    {
        var result: [PermissionKind: PermissionStatus] = [:]
        result[.microphone] = microphoneStatus
        result[.accessibility] = AXIsProcessTrusted() ? .granted : .notAsked
        // macOS applies a new grant when OpenHoot reopens; until then this still reads not granted.
        result[.screenRecording] = WindowPictures.allowed ? .granted : .notAsked
        return result
    }
}
