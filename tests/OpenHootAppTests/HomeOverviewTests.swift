import Foundation
import SwiftUI
import Testing

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// Home (owner 2026-12-02): the window opens on it, its numbers count dictation on this Mac
/// only.
@Suite @MainActor
struct HomeOverviewTests {
    @Test(arguments: [1.0, 2.0])
    func idleWaveStaysVisibleAtTheMinimumWindowSize(_ scale: Double) throws {
        let size = CGSize(width: MainWindowPlacement.minimum.width, height: 136)
        let view = MainTheme.panel.overlay { CaptureParticles.stageGlow(height: size.height) }.overlay {
            Canvas { graphics, bounds in
                var frame = CaptureParticleFrame()
                frame.stage = CGRect(origin: .zero, size: bounds)
                CaptureParticleRenderer.draw(frame, in: &graphics)
            }
        }
        .frame(width: size.width, height: size.height)
        // Render into sRGB once instead of converting a separate NSColor for every sample.
        let width = Int(size.width * scale)
        let height = Int(size.height * scale)
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(
                CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.scaleBy(x: scale, y: scale)
            ImageRenderer(content: view).render(rasterizationScale: scale) { _, draw in draw(context) }
        }
        // Sample the same middle half of the wave at both display scales.
        let quarter = height / 4
        let columns = Array(stride(from: 0, to: width, by: 4))
        let visible = columns.filter { x in
            (quarter..<(3 * quarter)).contains { y in
                let offset = (y * width + x) * 4
                let red = Double(pixels[offset]) / 255
                let blue = Double(pixels[offset + 2]) / 255
                return red < 0.68 && blue - red > 0.12
            }
        }
        #expect(visible.count > columns.count / 6)
    }

    @Test func theDockedSphereRemainsVisibleWhileTheFieldIsGatheringOrReturning() throws {
        let size = CGSize(width: 128, height: 128)
        let view = Canvas { graphics, bounds in
            var frame = CaptureParticleFrame()
            frame.stage = CGRect(origin: .zero, size: bounds)
            frame.slot = frame.stage.insetBy(dx: 24, dy: 24)
            frame.gather = 0.95
            frame.dock = 0.99
            CaptureParticleRenderer.draw(frame, in: &graphics)
        }
        .frame(width: size.width, height: size.height)
        let image = try #require(ImageRenderer(content: view).cgImage)
        let bitmap = NSBitmapImageRep(cgImage: image)
        let visible = (0..<bitmap.pixelsWide).filter { x in
            (0..<bitmap.pixelsHigh).contains { y in
                (bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.1
            }
        }
        #expect(visible.count > 20)
    }

    private func ink(_ frame: CaptureParticleFrame, columns: Range<Double>) throws -> Double {
        let view = Canvas { graphics, bounds in
            var frame = frame
            frame.stage = CGRect(origin: .zero, size: bounds)
            frame.slot = frame.dock > 0 ? frame.stage.insetBy(dx: 180, dy: 80) : nil
            CaptureParticleRenderer.draw(frame, in: &graphics)
        }
        .frame(width: 400, height: 200)
        let bitmap = NSBitmapImageRep(cgImage: try #require(ImageRenderer(content: view).cgImage))
        let width = Double(bitmap.pixelsWide)
        return (Int(columns.lowerBound * width)..<Int(columns.upperBound * width)).reduce(0) { sum, x in
            (0..<bitmap.pixelsHigh).reduce(sum) { $0 + Double(bitmap.colorAt(x: x, y: $1)?.alphaComponent ?? 0) }
        }
    }

    @Test func thinkingSendsTheTitlesLightAcrossTheField() throws {
        var frame = CaptureParticleFrame()
        // Half way through its two seconds the light is in the middle.
        frame.time = 1000
        let quiet = try ink(frame, columns: 0.4..<0.6)
        frame.light = 1
        #expect(try ink(frame, columns: 0.4..<0.6) > quiet * 1.5)
        #expect(try ink(frame, columns: 0..<0.1) < ink(frame, columns: 0.4..<0.6))
    }

    @Test func theSmallSphereIsGoneOnceItHasFaded() throws {
        var frame = CaptureParticleFrame()
        frame.gather = 1
        frame.dock = 1
        #expect(try ink(frame, columns: 0..<1) > 0)
        frame.shown = 0
        #expect(try ink(frame, columns: 0..<1) == 0)
    }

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
        tally.adjustWords(by: -2)
        #expect(OpenHootInputTally(defaults: defaults).words == 10 && tally.seconds == 4)
        tally.adjustWords(by: 2)
        let reopened = OpenHootInputTally(defaults: defaults)
        #expect(reopened.words == 12 && reopened.seconds == 4)
        let stored = defaults.dictionaryRepresentation().values.compactMap { $0 as? String }
        #expect(!stored.contains { $0.contains("活跃") }, "The words themselves are not kept")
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

    @Test func insightsDisplaysShortAndUnknownDurationsSeparately() {
        #expect(InsightsView.time(nil).map(\.0) == ["–"])
        #expect(InsightsView.time(0).map(\.0) == ["0"])
        #expect(InsightsView.time(0.2).map(\.0) == ["<1"])
        #expect(InsightsView.time(43).map(\.0) == ["43"])
        #expect(InsightsView.time(98.93).map(\.0) == ["1", "39"])
        #expect(InsightsView.time(119.9).map(\.0) == ["2"])
        #expect(InsightsView.time(2 * 3600 + 23 * 60).map(\.0) == ["2", "23"])
    }

    @Test func theLineUnderTheTitleLeavesOutWhatIsStillZero() {
        #expect(HomeSummary.text(openHootTasks: 0, savedMinutes: 0).isEmpty)
        #expect(
            HomeSummary.text(openHootTasks: 1, savedMinutes: 0)
                == L10n.text("语音助手用了 1 次", "1 Voice Assistant request"))
        #expect(
            HomeSummary.text(openHootTasks: 0, savedMinutes: 5)
                == L10n.text("比打字节省约 5 分钟", "About 5 min saved over typing"))
        #expect(
            HomeSummary.text(openHootTasks: 6, savedMinutes: 82)
                == L10n.text(
                    "语音助手用了 6 次，比打字节省约 1 小时 22 分",
                    "6 Voice Assistant requests, about 1 h 22 min saved over typing"))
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
        #expect(MainSection.allCases == [.home, .insights, .records, .tasks, .dictionary, .meetings, .settings])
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

    @Test func compactDictationHintFollowsTheShortcutWithoutChangingSettings() {
        let purpose = ShortcutPurpose.openHootInput
        let stored = defaults()
        let standard = HotkeyMonitor(defaults: stored)
        #expect(purpose.description(standard, recordingHere: false).text == CaptureShortcutText.dictationHint)
        #expect(
            purpose.description(standard, recordingHere: false, compact: true).text
                == L10n.text("短按或按住说话", "Tap or hold to dictate"))
        let fn = CaptureShortcut.modifierTap(keyCode: FunctionKey.code)
        CaptureShortcuts(openHootInput: fn.doubleTap, openHootTask: fn).save(in: stored)
        let custom = HotkeyMonitor(defaults: stored)
        #expect(
            purpose.description(custom, recordingHere: false, compact: true).text
                == L10n.text("双击开始说话", "Double-tap to dictate"))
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
