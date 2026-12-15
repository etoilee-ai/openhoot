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

/// Permissions offered during shortcut practice.
package enum PracticeAsk: CaseIterable, Hashable, Sendable {
    case microphone
    case accessibility
    case screenRecording
}

/// First launch practices the two shortcuts before presenting offline setup. Only the current
/// step survives a relaunch. A microphone session and its permission prompts never resume.
@MainActor @Observable
package final class OnboardingFlow {
    package enum Step: Int, CaseIterable, Sendable {
        case openHootInput = 1
        case openHootTask
        case setup
    }

    package enum Practice: Sendable { case openHootInput, openHootTask }

    package static let stepCount = Step.allCases.count
    package private(set) var step = 1 {
        didSet {
            guard oldValue != step else { return }
            stopPractice()
            cancelPermissionRequest()
            askedOnStep = []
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
    package private(set) var asked: Set<PracticeAsk> = []
    package private(set) var askedOnStep: Set<PracticeAsk> = []

    /// Display and request only this step's permissions. Home collects skipped grants.
    package var permissionRows: [PracticeAsk] {
        switch practice {
        case .openHootInput: [.microphone, .accessibility]
        case .openHootTask: [.screenRecording]
        case nil: []
        }
    }

    private var practicedSteps: Set<Int> = []
    package var practiced: Bool { practicedSteps.contains(step) }
    package private(set) var listening = false {
        didSet { if listening != oldValue { onListeningChanged?(listening) } }
    }
    package var microphone = PracticeMicrophone.off
    package var heardVoice = false
    package private(set) var presses = 0
    package private(set) var secondTap = false

    @ObservationIgnored package var onListeningChanged: (@MainActor (Bool) -> Void)?
    @ObservationIgnored package var onStepChanged: (@MainActor (Int) -> Void)?

    package init() {}

    package func resume(at savedStep: Int) {
        step = min(max(1, savedStep), Self.stepCount)
    }

    package func next() { step = min(step + 1, Self.stepCount) }
    package func back() { step = max(step - 1, 1) }

    package func isSetUp(granted: Set<PracticeAsk>) -> Bool {
        practiced || granted.isSuperset(of: permissionRows)
    }

    @discardableResult
    package func ask(_ permission: PracticeAsk) -> Bool {
        guard permissionRows.contains(permission) else { return false }
        asking = permission
        asked.insert(permission)
        askedOnStep.insert(permission)
        return true
    }

    /// Ignore late responses after leaving the step or closing the window.
    package func cancelPermissionRequest() { asking = nil }

    /// The next request belongs to this practice only. Moving on cancels the sequence.
    package func resolveAsk(granted: Set<PracticeAsk>) -> PracticeAsk? {
        guard let asking, granted.contains(asking) else { return nil }
        self.asking = nil
        return nextAsk(granted: granted)
    }

    /// A shortcut asks once per permission per launch. Subsequent tries can demonstrate the
    /// gesture even after a refusal, with no microphone input.
    package func nextAsk(granted: Set<PracticeAsk>) -> PracticeAsk? {
        permissionRows.first {
            !granted.contains($0) && !asked.contains($0)
        }
    }

    package func pressed(second: Bool) {
        guard practice != nil else { return }
        secondTap = second
        presses += 1
    }

    package func togglePractice() {
        guard practice != nil else { return }
        asking = nil
        if !listening { heardVoice = false }
        listening.toggle()
        if !listening { practicedSteps.insert(step) }
    }

    /// Closing the window or leaving a step cancels an unfinished try.
    package func stopPractice() { listening = false }
}
