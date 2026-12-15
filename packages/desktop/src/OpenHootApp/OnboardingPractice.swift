import Foundation
import OpenHootDesktop
import OpenHootPresentation
import OpenHootViews

extension AppController {
    /// Practice uses the same capsule and cues as capture. Only the level reaches the UI.
    func togglePractice(_ practice: OnboardingFlow.Practice) {
        let flow = mainWindow.onboardingFlow
        guard mainWindow.showsOnboarding, flow.practice == practice else { return }
        if !flow.listening {
            dictation.begin(practice == .openHootTask ? .task : .input, practice: true)
            sounds.play(practice == .openHootTask ? .wake : .inputStart)
        } else {
            sounds.play(.end)
            if practice == .openHootInput {
                dictation.finishing()
                let id = dictation.id
                Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(650))
                    guard let self, self.dictation.practice, self.dictation.id == id,
                        self.dictation.phase == .finishing
                    else { return }
                    self.dictation.hide()
                }
            }
        }
        flow.togglePractice()
    }

    /// This session has no helper, transcription or history consumer. Permission requests belong
    /// to the practice rows. If access is unavailable, the gesture still works silently.
    func practiceListening(_ listening: Bool) {
        let flow = mainWindow.onboardingFlow
        guard listening else {
            releasePracticeMicrophone()
            flow.microphone = .off
            if dictation.practice, dictation.phase == .listening { dictation.hide() }
            return
        }
        guard captureAudio == nil, let session = microphone.practice() else { return }
        practiceAudio = session
        guard !session.needsPermissionPrompt else {
            releasePracticeMicrophone()
            flow.microphone = .denied
            return
        }
        Task { [weak self] in
            guard let self, session.isCurrent, flow.listening else { return }
            let allowed = await session.authorize()
            guard session.isCurrent, flow.listening else { return }
            guard allowed else {
                releasePracticeMicrophone()
                flow.microphone = .denied
                return
            }
            do throws(AudioSourceError) {
                try session.listen(
                    meter: meter,
                    onFrame: { frame in
                        // About -38 dBFS, above the noise of a quiet room.
                        if !flow.heardVoice, frame.level >= 0.3 { flow.heardVoice = true }
                    },
                    onFailure: { [weak self] problem in
                        self?.releasePracticeMicrophone()
                        flow.microphone = .failed(problem.message)
                    })
                flow.microphone = .open
            } catch {
                releasePracticeMicrophone()
                flow.microphone = .failed(error.message)
            }
        }
    }

    private func releasePracticeMicrophone() {
        practiceAudio?.stop()
        practiceAudio = nil
    }
}
