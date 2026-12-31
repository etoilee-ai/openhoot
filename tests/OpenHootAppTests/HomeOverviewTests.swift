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

    private func ink(_ frame: CaptureParticleFrame, columns: Range<Double>) throws -> Double {
        let view = Canvas { graphics, bounds in
            var frame = frame
            frame.stage = CGRect(origin: .zero, size: bounds)
            frame.wave = frame.stage.insetBy(dx: 20, dy: 66)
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

    @Test func theLightCrossesTheRowAboveTheWords() throws {
        var frame = CaptureParticleFrame()
        frame.gather = 1
        frame.unfold = 1
        frame.time = 1000
        frame.light = 1
        #expect(try ink(frame, columns: 0.4..<0.6) > ink(frame, columns: 0.05..<0.25) * 1.5)
    }

    @Test func aLouderVoiceRaisesTheNewestBarsAtTheRight() throws {
        var frame = CaptureParticleFrame()
        frame.gather = 1
        frame.unfold = 1
        let silent = try ink(frame, columns: 0.8..<1)
        #expect(silent > 0, "Silence stays a row of dots")
        frame.levels = Array(repeating: 0.3, count: 12)
        let quiet = try ink(frame, columns: 0.8..<1)
        frame.levels = Array(repeating: 1, count: 12)
        #expect(quiet > silent * 1.5)
        #expect(try ink(frame, columns: 0.8..<1) > quiet * 1.5)
        frame.levels = []
        let before = try ink(frame, columns: 0..<0.5)
        frame.levels = Array(repeating: 1, count: 12)
        #expect(try ink(frame, columns: 0..<0.5) == before)
    }

    @Test func theSphereComesFirstAndOpensIntoTheBarsWithTheWords() throws {
        let motion = CaptureParticleMotion()
        let stage = CGRect(x: 0, y: 0, width: 400, height: 200)
        func run(_ frames: Range<Int>, gathered: Bool = true, row: Bool) -> CaptureParticleFrame {
            var frame = CaptureParticleFrame()
            for n in frames {
                frame = motion.advance(
                    to: Date(timeIntervalSinceReferenceDate: Double(n) / 60), gathered: gathered, row: row,
                    thinking: false, beats: (count: 0, levels: []), still: false, stage: stage, wave: stage)
            }
            return frame
        }
        _ = run(0..<10, gathered: false, row: false)
        let sphere = run(10..<200, row: false)
        #expect(sphere.gather >= CaptureParticleMotion.settled && sphere.unfold == 0)
        #expect(try ink(sphere, columns: 0.4..<0.6) > 10 * ink(sphere, columns: 0..<0.2))
        #expect(run(200..<400, row: true).unfold == 1)
        #expect(run(400..<600, row: false).unfold == 0, "The next recording starts with the sphere")
    }

    @Test func aLongSentenceKeepsItsLastTwoShortLines() {
        func lines(_ texts: [String], width: CGFloat = 680) -> [LiveWords.Line] {
            LiveWords.lines(
                texts.enumerated().map { .init(index: $0.offset, text: $0.element, provisional: false) }, size: 22,
                width: width)
        }
        let said = "下面的按钮可以切换音量。"
        let long = lines([String(repeating: said, count: 8)])
        #expect(long.map(\.id.line) == Array(long[0].id.line..<long[0].id.line + long.count))
        #expect(long[0].text.count >= 24 && long[0].text.count <= 32, "About thirty characters a line")
        let one = lines(["One."]).map(\.id)
        let two = lines(["One.", "Two."]).map(\.id)
        let three = lines(["One.", "Two.", "Three."])
        #expect(three.map(\.text) == ["One.", "Two.", "Three."])
        #expect(LiveWords.rows(from: one, to: two) == 0, "The second line has room")
        #expect(LiveWords.rows(from: two, to: three.map(\.id)) == 1)
        #expect(LiveWords.rows(from: two, to: two) == 0 && LiveWords.rows(from: two, to: one) == 0)
        #expect(lines([]).isEmpty && lines(["Word"], width: 0).count == 4)
    }

    @Test func earlyWordsWaitForTheSphere() {
        let motion = CaptureParticleMotion()
        for n in 0..<120 {
            let frame = motion.advance(
                to: Date(timeIntervalSinceReferenceDate: Double(n) / 60), gathered: n > 5, row: n > 30,
                thinking: false, beats: nil, still: false, stage: .zero, wave: .zero)
            #expect(frame.unfold == 0 || frame.gather >= CaptureParticleMotion.settled)
        }
    }

    @Test func aBarGrowsWithLoudnessAndIgnoresAQuietRoom() {
        #expect(CaptureWave.share(of: Double(LevelMeter.normalized(rms: 0.003))) == 0, "Near -50 dBFS")
        let levels = stride(from: 0.2, through: 0.8, by: 0.1).map(CaptureWave.share)
        #expect(zip(levels, levels.dropFirst()).allSatisfy { $0 < $1 })
        #expect(CaptureWave.share(of: 1) == 1)
    }

    @Test func theMeterCutsSoundIntoEvenBeats() {
        let meter = LevelMeter()
        let loud = [Int16](repeating: 8000, count: 1600).withUnsafeBufferPointer { Data(buffer: $0) }
        meter.record(loud, level: 1)
        #expect(meter.latestBeats.count == 1, "100 ms hold one whole beat of 60")
        meter.record(loud, level: 1)
        meter.record(Data(count: 3200), level: 0)
        let beats = meter.latestBeats
        #expect(beats.count == 5 && beats.levels.count == 5)
        #expect(beats.levels[0] > 0.7 && beats.levels[4] == 0)
        meter.silence()
        #expect(meter.latestBeats.levels.isEmpty && meter.latestBeats.count == 5)
    }

    @Test func theBarsShowEachBeatOnceAndSettleAfterTheRecording() {
        let motion = CaptureParticleMotion()
        let stage = CGRect(x: 0, y: 0, width: 400, height: 250)
        func step(_ n: Int, thinking: Bool = false, beats: (Int, [Float])?) -> CaptureParticleFrame {
            motion.advance(
                to: Date(timeIntervalSinceReferenceDate: Double(n) / 60), gathered: true, row: true, thinking: thinking,
                beats: beats.map { (count: $0.0, levels: $0.1) }, still: false, stage: stage, wave: stage)
        }
        for n in 0..<10 { _ = step(n, beats: (0, [])) }
        var frame = CaptureParticleFrame()
        for n in 10..<40 { frame = step(n, beats: (2, [0.5, 0.75])) }
        #expect(frame.levels.filter { $0 == CaptureWave.share(of: 0.5) }.count == 1)
        #expect(frame.levels.filter { $0 == CaptureWave.share(of: 0.75) }.count == 1)
        for n in 40..<140 { frame = step(n, thinking: true, beats: nil) }
        #expect(frame.levels.allSatisfy { $0 < 0.01 } && frame.slide < 0.01)
    }

    @Test(arguments: [CGFloat(176), 219, 220, 400])
    func barsWordsAndTaskStandApartInsideTheStage(_ height: CGFloat) {
        let layout = LiveStageLayout(stageHeight: height)
        let wave = layout.wave(in: CGRect(x: 0, y: 0, width: 800, height: height), side: 32)
        #expect(wave.minX == 32 && wave.maxX == 768)
        #expect(wave.minY >= 0 && wave.maxY < layout.words)
        #expect(layout.words + 2 * layout.line + 8 + 22 <= height)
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
