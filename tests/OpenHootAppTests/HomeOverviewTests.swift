import Foundation
import SwiftUI
import Testing

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// Home (owner 2026-12-02): the window opens on it, its numbers count dictation on this Mac
/// only. The current session summary is separate from the saved totals.
@Suite @MainActor
struct HomeOverviewTests {
    private func defaults() -> UserDefaults {
        let name = "openhoot.tests.home.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        return defaults
    }

    @Test func chineseCountsByCharacterAndOtherLanguagesByWord() {
        #expect(OpenHootInputTally.count("帮我查一下上周的活跃用户") == 12)
        #expect(OpenHootInputTally.count("你好，世界！") == 4, "Punctuation does not count")
        #expect(OpenHootInputTally.count("Hello world") == 2)
        #expect(OpenHootInputTally.count("用 Claude 写一个 PR") == 6)
        #expect(OpenHootInputTally.count("don't re-run it") == 3)
        #expect(OpenHootInputTally.count("  \n") == 0)
    }

    @Test func openHootInputAddsUpOnThisMacAndKeepsNoWords() {
        let defaults = defaults()
        let tally = OpenHootInputTally(defaults: defaults)
        #expect(tally.words == 0 && tally.savedMinutes == 0)
        tally.record("帮我查一下上周的活跃用户", spoken: 4)
        tally.record("", spoken: 30)
        #expect(tally.words == 12 && tally.seconds == 4, "Nothing typed adds nothing")
        let reopened = OpenHootInputTally(defaults: defaults)
        #expect(reopened.words == 12 && reopened.seconds == 4)
        let stored = defaults.dictionaryRepresentation().values.compactMap { $0 as? String }
        #expect(!stored.contains { $0.contains("活跃") }, "The words themselves are not kept")
    }

    @Test func sessionOutcomesCountOnceAndDoNotPersist() {
        let storage = defaults()
        let tally = OpenHootInputTally(defaults: storage)
        let attempt = tally.beginAttempt()
        var transcript = DictationTranscript(text: "private", ended: true, id: "never-saved")
        transcript.recognitionMS = 42
        transcript.polishFailed = true
        attempt.finish(.inserted, transcript: transcript)
        attempt.finish(.timeout)
        for outcome in [DictationStatistics.Outcome.copied, .unconfirmed, .empty, .copyFailed, .cancelled] {
            tally.beginAttempt().finish(outcome)
        }
        let stats = tally.statistics
        #expect(stats.count == 6)
        #expect(stats.attempts == 5)
        #expect(stats.delivered == 2)
        #expect(stats.failures == 1)
        #expect(stats.recognition?.median == 42)
        #expect(stats.polish == nil && stats.polishFailures == 1)
        #expect(tally.words == 0)
        #expect(OpenHootInputTally(defaults: storage).statistics.count == 0)
    }

    @Test func sessionTimingsUseOnlyTheLatestHundredSamples() {
        let tally = OpenHootInputTally(defaults: defaults())
        tally.beginAttempt().finish(.cancelled)
        for i in 1...100 {
            var value = DictationTranscript(text: "", ended: true)
            value.recognitionMS = i
            value.polishMS = i == 1 ? 0 : nil
            tally.beginAttempt().finish(.copied, transcript: value)
        }
        #expect(tally.statistics.count == 100)
        #expect(tally.statistics.count(.cancelled) == 0)
        #expect(tally.statistics.recognition?.median == 51)
        #expect(tally.statistics.recognition?.p95 == 95)
        #expect(tally.statistics.polish?.count == 1)
        #expect(tally.statistics.polish?.median == 0)
    }

    @Test func emptyOrInvalidSamplesDoNotImplyZeroLatencyOrSuccess() {
        let tally = OpenHootInputTally(defaults: defaults())
        tally.beginAttempt().finish(.cancelled)
        #expect(tally.statistics.attempts == 0)
        var value = DictationTranscript(text: "", ended: true, failed: true)
        value.recognitionMS = -1
        tally.beginAttempt().finish(.recognitionFailed, transcript: value)
        tally.beginAttempt().finish(.timeout)
        tally.beginAttempt().finish(.captureFailed)
        #expect(tally.statistics.attempts == 3)
        #expect(tally.statistics.failures == 3)
        #expect(tally.statistics.delivered == 0)
        #expect(tally.statistics.recognition == nil)
    }

    @Test func savedTimeIsTypingAtFortyLessSpeakingNeverBelowZero() {
        let tally = OpenHootInputTally(defaults: defaults())
        tally.record(String(repeating: "字", count: 400), spoken: 300)
        #expect(tally.savedMinutes == 5, "400 at 40 a minute is 10 minutes, less 5 spoken")
        let slow = OpenHootInputTally(defaults: defaults())
        slow.record("好", spoken: 120)
        #expect(slow.savedMinutes == 0)
        #expect(HomeStats.saved(5).map(\.0) == ["5"])
        #expect(HomeStats.saved(60).map(\.0) == ["1"])
        #expect(HomeStats.saved(125).map(\.0) == ["2", "5"])
    }

    @Test func speakingTimeRunsFromStartToTheStop() {
        let model = DictationModel()
        let start = Date(timeIntervalSince1970: 1_000)
        model.begin(at: start)
        #expect(model.speakingTime(at: start.addingTimeInterval(2)) == 2, "Still listening")
        model.finishing(at: start.addingTimeInterval(3))
        #expect(
            model.speakingTime(at: start.addingTimeInterval(9)) == 3, "Polishing is not speaking")
        model.begin(at: start.addingTimeInterval(20))
        #expect(model.speakingTime(at: start.addingTimeInterval(21)) == 1)
    }

    @Test func theWindowOpensOnHomeWhereTheCaptureUnderWayShows() {
        let state = MainWindowState()
        #expect(state.selection == .home)
        #expect(MainSection.allCases == [.home, .records, .tasks, .settings])
        #expect(MainSection.sidebar == [.home, .records, .tasks])
        state.reveal(SentenceRef(meetingID: "m1", n: 1))
        #expect(state.selection == .home && state.liveTranscriptOpen)
    }

    @Test func voiceAssistantHasTheSameNameWithAndWithoutAShortcut() {
        let assistant = ShortcutPurpose.openHootTask
        let shortcut = AppText("双击右 ⌥", "Double-tap right ⌥")
        #expect(assistant.title == L10n.text("语音助手", "Voice Assistant"))
        #expect(assistant.menuTitle(shortcut: nil) == assistant.title)
        #expect(
            assistant.menuTitle(shortcut: shortcut)
                == L10n.text("语音助手（双击右 ⌥）", "Voice Assistant (Double-tap right ⌥)"))
    }

    @Test func aTapStartsDictationAndADoubleTapStartsVoiceAssistant() {
        let hotkey = HotkeyMonitor(defaults: defaults())
        let title = hotkey.title(for: .openHootTask).text
        #expect(ShortcutPurpose.openHootInput.keys(hotkey) == [title])
        let task = ShortcutPurpose.openHootTask.keys(hotkey)
        #expect(task?.count == 2 && task?.last == title)
    }

    @Test func bindingFnKeepsTheDescriptionOfEachOpenHootMode() throws {
        let hotkey = HotkeyMonitor(defaults: defaults())
        for purpose in ShortcutPurpose.allCases {
            let before = purpose.description(hotkey, recordingHere: false)
            try hotkey.switchTo(.modifierTap(keyCode: FunctionKey.code), for: purpose)
            let after = purpose.description(hotkey, recordingHere: false)
            #expect(after.text == before.text)
            #expect(!after.warns)
            hotkey.restoreStandard(for: purpose)
        }
    }

    @Test func aLegacyTaskCombinationKeepsASeparateOpenHootInputBinding() {
        let defaults = defaults()
        defaults.set("key:49:3", forKey: AppPreferences.captureShortcutKey)
        let hotkey = HotkeyMonitor(defaults: defaults)
        guard case .combination = hotkey.shortcuts.openHootTask else {
            Issue.record("⌃⌥Space should be saved as a combination")
            return
        }
        #expect(ShortcutPurpose.openHootInput.keys(hotkey) == [hotkey.title(for: .openHootInput).text])
        #expect(ShortcutPurpose.openHootTask.keys(hotkey) == [hotkey.title(for: .openHootTask).text])
    }
}
