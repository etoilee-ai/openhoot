import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

package enum PracticeMicrophone: Equatable, Sendable {
    case off
    case open
    case denied
    case failed(AppText)
}

/// Permissions required by the two shortcut practice steps.
package enum PracticeAsk: CaseIterable, Hashable, Sendable {
    case microphone
    case accessibility
    case screenRecording
}

/// First launch keeps the current step and an explicit choice to skip screen recording.
/// A microphone session and its permission prompts never resume.
@MainActor @Observable
package final class OnboardingFlow {
    package enum Step: Int, CaseIterable, Sendable {
        case openHootInput = 1
        case openHootTask
        case setup

        fileprivate var permissions: [PracticeAsk] {
            switch self {
            case .openHootInput: [.microphone, .accessibility]
            case .openHootTask: [.screenRecording]
            case .setup: []
            }
        }
    }

    package enum Practice: Sendable { case openHootInput, openHootTask }

    package static let stepCount = Step.allCases.count
    package private(set) var deferredScreenRecording = false
    package private(set) var step = 1 {
        didSet {
            guard oldValue != step else { return }
            if !isLastStep { deferredScreenRecording = false }
            stopPractice()
            cancelPermissionRequest()
            heardVoice = false
            onStepChanged?(step)
        }
    }
    package var isLastStep: Bool { step == Self.stepCount }
    // Keep unconfirmed choices when switching languages or going back a step.
    package var picked: ExecutorsSnapshot.ID?
    package var sharingChoice: Bool?
    package var checkedAgentSessionID: UUID?

    package var practice: Practice? {
        switch Step(rawValue: step) {
        case .openHootInput: .openHootInput
        case .openHootTask: .openHootTask
        default: nil
        }
    }

    package private(set) var asking: PracticeAsk?

    /// The order shown on this page also determines which permission is requested first.
    package var permissionRows: [PracticeAsk] { Step(rawValue: step)?.permissions ?? [] }

    private var practicedSteps: Set<Int> = []
    package var practiced: Bool { practicedSteps.contains(step) }
    package private(set) var listening = false {
        didSet { if listening != oldValue { onListeningChanged?(listening) } }
    }
    package var microphone = PracticeMicrophone.off
    package var heardVoice = false
    package private(set) var presses = 0
    package private(set) var secondTap = false
    package private(set) var shortcutDown = false

    @ObservationIgnored package var onListeningChanged: (@MainActor (Bool) -> Void)?
    @ObservationIgnored package var onStepChanged: (@MainActor (Int) -> Void)?

    package init() {}

    package func resume(at savedStep: Int, deferredScreenRecording: Bool = false) {
        step = min(max(1, savedStep), Self.stepCount)
        self.deferredScreenRecording = isLastStep && deferredScreenRecording
    }

    package func skipScreenRecording(granted: Set<PracticeAsk>) {
        guard practice == .openHootTask, asking == nil else { return }
        reconcile(granted: granted)
        guard practice == .openHootTask else { return }
        deferredScreenRecording = !granted.contains(.screenRecording)
        next(granted: granted)
    }

    private func firstMissingStep(granted: Set<PracticeAsk>) -> Step? {
        Step.allCases.first { step in
            if step == .openHootTask && deferredScreenRecording { return false }
            return !granted.isSuperset(of: step.permissions)
        }
    }

    /// A completed practice never substitutes for a grant on this or an earlier page.
    package func isSetUp(granted: Set<PracticeAsk>) -> Bool {
        guard let missing = firstMissingStep(granted: granted) else { return true }
        return step < missing.rawValue
    }

    /// Resuming or revoking a permission can send the person back. A grant alone never moves them on.
    package func reconcile(granted: Set<PracticeAsk>) {
        guard let missing = firstMissingStep(granted: granted), missing.rawValue < step else { return }
        step = missing.rawValue
    }

    package func next(granted: Set<PracticeAsk>) {
        let limit = firstMissingStep(granted: granted)?.rawValue ?? Self.stepCount
        step = min(step + 1, limit)
    }

    package func back() { step = max(step - 1, 1) }

    @discardableResult
    package func ask(_ permission: PracticeAsk) -> Bool {
        guard asking == nil, permissionRows.contains(permission) else { return false }
        asking = permission
        return true
    }

    /// Ignore late responses after leaving the step or closing the window.
    package func cancelPermissionRequest() { asking = nil }

    /// A grant only changes the available action. Each request needs its own click or shortcut.
    package func nextAsk(granted: Set<PracticeAsk>) -> PracticeAsk? {
        permissionRows.first { !granted.contains($0) }
    }

    package func pressed(second: Bool) {
        guard practice != nil else { return }
        shortcutDown = true
        secondTap = second
        presses += 1
    }

    package func releaseShortcut() { shortcutDown = false }

    package func togglePractice() {
        guard practice != nil else { return }
        asking = nil
        if !listening { heardVoice = false }
        listening.toggle()
        if !listening { practicedSteps.insert(step) }
    }

    /// Closing the window or leaving a step cancels an unfinished try.
    package func stopPractice() {
        releaseShortcut()
        listening = false
    }
}
