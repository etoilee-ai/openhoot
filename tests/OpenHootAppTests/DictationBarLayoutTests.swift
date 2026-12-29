import AppKit
import OpenHootContracts
import SwiftUI
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

/// One shape at the bottom of the screen in all its states, drawn in windows that are never shown.
@Suite(.serialized) @MainActor
struct DictationBarLayoutTests {
    typealias Look = DictationBarLook

    /// One state, with everything the view needs.
    @MainActor final class Scene {
        let model = DictationModel()
        let stage: DictationBarStage
        let meter = LevelMeter()
        var actions = DictationBarController.Actions()

        init(
            _ display: AppPreferences.SpeakingDisplay = .voice, over: Bool = false, voice: Float = 0,
            _ set: (DictationModel) -> Void
        ) {
            stage = DictationBarStage { display }
            stage.over = over
            set(model)
            if voice > 0 { speak(voice) }
        }

        /// A steady voice up to now, in deliveries of 100 ms.
        private func speak(_ loudness: Float) {
            let start = Date().addingTimeInterval(-0.8)
            for frame in 0..<72 {
                if frame.isMultiple(of: 6) {
                    let samples = (0..<1_600).map { index in
                        Int16(sin(Float(frame * 1_600 + index) * 0.0861) * loudness * 32_767)
                    }
                    meter.record(samples.withUnsafeBufferPointer { Data(buffer: $0) }, level: 0.6)
                }
                stage.bars.advance(
                    to: start.addingTimeInterval(Double(frame) / 60), window: meter.window, motion: .voice)
            }
        }

        var view: some View { DictationBarView(model: model, meter: meter, stage: stage, actions: actions) }

        func host(width: CGFloat = 480, height: CGFloat = 420, moving: Bool = false) -> (host: NSView, window: NSWindow)
        {
            _ = NSApplication.shared
            let size = CGSize(width: width, height: height)
            let host = FirstClickHostingView(
                rootView: view.frame(width: width, height: height).background(Color.white)
                    .environment(\.forceReduceMotion, !moving).environment(\.accessibilityEnabled, true))
            host.sizingOptions = []
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
                defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            host.layoutSubtreeIfNeeded()
            return (host, window)
        }
    }

    static func said(_ model: DictationModel, _ firm: String, _ loose: String = "") {
        model.heard(.init(text: firm, id: model.id))
        model.heard(.init(text: firm, unconfirmed: loose, id: model.id))
    }

    private func shape(_ scene: Scene) throws -> CGRect {
        let (host, window) = scene.host()
        return try withExtendedLifetime(window) { try shape(in: host) }
    }

    /// The dark shape on white, measured apart from what the views say about themselves.
    private func shape(in host: NSView) throws -> CGRect {
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let scale = CGFloat(bitmap.pixelsWide) / host.bounds.width
        func dark(_ x: Int, _ y: Int) -> Bool {
            (bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)?.redComponent ?? 1) < 0.35
        }
        // Just inside the lower edge nothing but the shape is drawn.
        let row = bitmap.pixelsHigh - Int((DictationBarController.floor + 2.5) * scale)
        let xs = (0..<bitmap.pixelsWide).filter { dark($0, row) }
        let (left, right) = (try #require(xs.first), try #require(xs.last))
        let column = left + Int(8 * scale)
        let ys = (0..<bitmap.pixelsHigh).filter { dark(column, $0) }
        let (top, bottom) = (try #require(ys.first), try #require(ys.last))
        return CGRect(
            x: CGFloat(left) / scale, y: CGFloat(top) / scale, width: CGFloat(right - left + 1) / scale,
            height: CGFloat(bottom - top + 1) / scale)
    }

    private func expect(_ frame: CGRect, width: CGFloat, height: CGFloat = 34, _ comment: Comment? = nil) {
        #expect(abs(frame.width - width) <= 2 && abs(frame.height - height) <= 2, comment)
        #expect(abs(frame.midX - 240) <= 1 && abs(frame.maxY - 380) <= 1, "Centred, its lower edge fixed")
    }

    @Test func theRowIsAsWideAsWhatItHolds() async throws {
        try await withInterface(in: .english) {
            expect(try shape(Scene { $0.begin() }), width: 108)
            expect(try shape(Scene(over: true) { $0.begin() }), width: 130)
            expect(try shape(Scene(over: true) { $0.begin(practice: true) }), width: 108, "Practice has no buttons")
            let long = Scene { $0.begin(at: Date().addingTimeInterval(-43)) }
            let length = try shape(long).width
            #expect(length > 116 && length < 126)
            let stopped = Scene(over: true) {
                $0.begin()
                $0.finishing()
            }
            expect(try shape(stopped), width: 108)
            expect(
                try shape(
                    Scene {
                        $0.begin()
                        $0.show(.pasted)
                    }), width: 108)
        }
    }

    /// Whatever a dictation can end with fits in one row, in both languages.
    @Test(arguments: AppLanguage.allCases) func everyResultFits(language: AppLanguage) async throws {
        try await withInterface(in: language) {
            let results: [DictationModel.Phase] = [
                .copied, .pasteUnconfirmed, .failed, .deliveryFailed, .unheard, .reviewFailed, .polishFailed, .canceled,
            ]
            @MainActor func fits(_ model: DictationModel) throws {
                let look = try #require(look(model))
                let words = try #require(look.words, "\(model.phase) says so in words")
                let text = (words as NSString).size(withAttributes: [
                    .font: NSFont.systemFont(ofSize: 13, weight: .medium)
                ])
                let button: CGFloat = look.action == nil ? 0 : 60
                #expect(text.width + 32 + button <= DictationPillFrame.widths.upperBound, "\(words)")
            }
            let model = DictationModel()
            for kind in [DictationModel.Kind.input, .task] {
                for result in results {
                    model.begin(kind)
                    model.show(result)
                    try fits(model)
                }
            }
            model.offer(.init(spoken: "move all of this", text: "Something else"), spoken: "", restorable: true)
            #expect(model.changes?.rewritten == true)
            try fits(model)
            model.showRestoreFailed()
            try fits(model)
        }
    }

    private func look(
        _ model: DictationModel, after time: TimeInterval = 0,
        display: AppPreferences.SpeakingDisplay = .voice, over: Bool = false
    ) -> Look? {
        Look(model, at: model.startedAt.addingTimeInterval(time), display: display, over: over)
    }

    @Test func aRecordingShowsItsLengthSilenceAndButtons() async throws {
        try await withInterface(in: .english) {
            let model = DictationModel()
            #expect(look(model) == nil && !Look.takesClicks(model))
            model.begin()
            #expect(look(model)?.bars == .voice && look(model)?.words == nil && look(model)?.buttons == false)
            #expect(look(model, after: 29)?.clock == nil && look(model, after: 30)?.clock == "0:30")
            #expect(look(model, after: 72)?.clock == "1:12" && look(model, after: 3_725)?.clock == "1:02:05")
            #expect(look(model, over: true)?.buttons == true && Look.takesClicks(model))
            model.sound(level: 0, at: model.startedAt)
            #expect(look(model, after: 3.9)?.bars == .voice)
            #expect(look(model, after: 4)?.bars == .still && look(model, after: 4)?.words == "No sound detected")
            model.begin(practice: true)
            let practice = look(model, after: 60, display: .bottom, over: true)
            #expect(practice?.clock == nil && practice?.buttons == false && practice?.panel == nil)
            #expect(!Look.takesClicks(model))
        }
    }

    @Test func waitingSaysWhatItIsDoingAfterAWhile() async throws {
        try await withInterface(in: .english) {
            let model = DictationModel()
            model.begin()
            model.finishing(at: model.startedAt)
            #expect(look(model)?.bars == .sweep && look(model, after: 3.9)?.words == nil)
            #expect(look(model, after: 4)?.words == "Transcribing…")
            #expect(look(model, over: true)?.buttons == false && !Look.takesClicks(model))
            let draft = DictationTranscript(text: "Hello", ended: true, id: model.id)
            _ = model.takeTextForInsertion(draft)
            model.waitForReview(id: model.id)
            #expect(look(model, after: 4)?.words == "Checking…", "The words are in the field already")
            model.reviewStatus(.checking, id: model.id)
            #expect(look(model)?.words == "Checking…" && look(model)?.bars == .sweep)
        }
    }

    @Test func onlyADictationCanBeBroughtBack() {
        let model = DictationModel()
        for kind in [DictationModel.Kind.input, .task] {
            model.begin(kind)
            model.cancel()
            #expect(look(model)?.action == (kind == .input ? .undo : nil))
            #expect(Look.takesClicks(model) == (kind == .input))
            model.hide()
        }
    }

    // MARK: Words at the bottom

    @Test func thePanelGrowsToThreeLinesAndNeverShrinks() async throws {
        let sentence =
            "Let’s move the review to Monday at ten, and book the bigger room on the 12th floor so the whole team can join"
        func height(_ words: String) throws -> CGRect {
            try shape(
                Scene(.bottom) {
                    $0.begin()
                    Self.said($0, words)
                })
        }
        expect(try height(""), width: 320, height: 58, "As wide from the start")
        expect(try height("Let’s move the review"), width: 320, height: 58)
        expect(try height(String(sentence.prefix(70))), width: 320, height: 78)
        expect(try height(sentence), width: 320, height: 98)
        expect(try height(String(repeating: sentence + " ", count: 30)), width: 320, height: 98)

        let scene = Scene(.bottom) {
            $0.begin()
            Self.said($0, sentence)
        }
        let (host, window) = scene.host()
        try await waitForLayout(in: host) { abs(scene.stage.frame.height - 98) < 1 }
        Self.said(scene.model, "Let’s")
        try await waitForLayout(in: host) {
            value(of: accessibilityNode("dictation-bar", in: host)) == "Let’s"
        }
        #expect(abs(scene.stage.frame.height - 98) < 1)
        scene.model.finishing()
        try await waitForLayout(in: host) { abs(scene.stage.frame.height - 34) < 1 }
        window.contentView = nil
    }

    /// Words change several times a second. Only another line moves the shape, and nothing asks for
    /// the time once there is nothing left to wait for.
    @Test func onlyALineOrAStateMovesTheShape() throws {
        let model = DictationModel()
        model.begin()
        @MainActor func layout(_ words: String, after time: TimeInterval = 0) throws -> Look {
            Self.said(model, words)
            return try #require(look(model, after: time, display: .bottom)).layout
        }
        let one = try layout("Let’s move")
        #expect(try layout("Let’s move the review") == one)
        #expect(try layout("Let’s move the review", after: 31) != one, "The clock comes")
        #expect(try layout("Let’s move the review", after: 31) == layout("Let’s move it", after: 75))
        let sentence = "Let’s move the review to Monday at ten, and book the bigger room "
        let two = try layout(sentence)
        #expect(two != one && two.panel?.count == 2)
        let three = try layout(sentence + sentence)
        #expect(three.panel?.count == 3)
        #expect(try layout(sentence + sentence + sentence) != three, "The oldest line leaves")

        #expect(Look.watchesTime(model))
        model.finishing()
        #expect(Look.watchesTime(model))
        for result in [DictationModel.Phase.pasted, .canceled, .copied, .changed] {
            model.show(result)
            #expect(!Look.watchesTime(model))
        }
        model.hide()
        #expect(!Look.watchesTime(model))
    }

    @Test func theLastLinesStayWithTheirLooseWords() {
        let lines = DictationLines.wrap(
            firm: "one two three four five six seven ", loose: "eight nine", size: 14, width: 80, last: 3)
        #expect(lines.count == 3)
        #expect(lines.map(\.firm).joined(separator: " ").contains("seven"))
        #expect(lines.last?.loose.hasSuffix("nine") == true && lines.first?.loose.isEmpty == true)
        #expect(lines.allSatisfy { !($0.firm + $0.loose).hasSuffix(" ") })
        #expect(DictationLines.wrap(firm: "", loose: "", size: 14, width: 80, last: 3).isEmpty)
        #expect(DictationLines.wrap(firm: "a\nb", loose: "", size: 14, width: 80, last: 3).map(\.firm) == ["a", "b"])
        let long = String(repeating: "会议改到周一👨‍👩‍👧‍👦。", count: 400)
        let tail = DictationLines.wrap(firm: long, loose: "好", size: 14, width: 292, last: 3)
        #expect(tail.count == 3 && tail.last?.loose == "好")
        #expect(tail.dropLast().allSatisfy { long.contains($0.firm) })
    }

    @Test func wordsShowWhereThePersonChose() throws {
        let suite = "DictationBarLayoutTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let stage = DictationBarStage { AppPreferences.speakingDisplay(in: defaults) }
        let model = DictationModel()
        model.begin()
        // An old choice that left password fields out never turns the words on everywhere.
        defaults.set(true, forKey: "openhoot.capsuleLiveText")
        #expect(stage.display(of: model) == .voice)
        defaults.set(true, forKey: AppPreferences.capsuleLiveTextKey)
        #expect(stage.display(of: model) == .bottom)
        AppPreferences.setSpeakingDisplay(.cursor, in: defaults)
        #expect(stage.display(of: model) == .cursor)
        stage.lostCaret = model.id
        #expect(stage.display(of: model) == .bottom, "For the rest of this dictation")
        model.begin()
        #expect(stage.display(of: model) == .cursor)
        model.begin(.task)
        #expect(stage.display(of: model) == .bottom, "A request is not typed at the cursor")
    }

    // MARK: Acting

    /// The bar's own kind of panel, transparent and outside every screen. Buttons only react, and
    /// timelines only run as they do for a person, in a window that is up.
    private func panel(_ scene: Scene, moving: Bool = false) -> (host: NSView, panel: NSPanel) {
        let (host, window) = scene.host(moving: moving)
        window.contentView = nil
        let panel = DictationBarController.overlay(size: host.frame.size)
        panel.contentView = host
        panel.alphaValue = 0
        panel.setFrameOrigin(CGPoint(x: -20_000, y: -20_000))
        panel.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        return (host, panel)
    }

    @Test func theFirstClickOnAButtonActs() async throws {
        var pressed: [String] = []
        let scene = Scene(over: true) { $0.begin() }
        scene.actions = .init(cancel: { pressed.append("cancel") }, done: { pressed.append("done") })
        let (host, panel) = panel(scene)
        defer { panel.close() }
        #expect(host.acceptsFirstMouse(for: nil))
        // 130 wide around 240: ✕ from 251, ✓ from 277, each 22 wide.
        for x in [262, 288] {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: type, location: CGPoint(x: x, y: 57), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                panel.sendEvent(event)
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        #expect(pressed == ["cancel", "done"])
        #expect(!panel.isKeyWindow)
    }

    /// Not only before and after, but in every frame on the way.
    @Test func theShapeChangesAroundItsLowerMiddle() async throws {
        let scene = Scene(.bottom) {
            $0.begin()
            Self.said($0, "Let’s move")
        }
        let (host, panel) = panel(scene, moving: true)
        defer { panel.close() }
        let changes: [@MainActor () -> Void] = [
            { Self.said(scene.model, "Let’s move the review to Monday at ten, and book the bigger room") },
            { scene.model.finishing() },
        ]
        for change in changes {
            change()
            let end = ContinuousClock.now + .milliseconds(250)
            while ContinuousClock.now < end {
                let frame = try shape(in: host)
                #expect(abs(frame.midX - 240) <= 1.5 && abs(frame.maxY - 380) <= 1.5)
                // Measuring takes the main actor, which other tests wait for.
                try await Task.sleep(for: .milliseconds(40))
            }
        }
        #expect(try shape(in: host).width < 116)
    }

    /// A timeline goes on in a window that was ordered out, so the bars have to leave the view.
    @Test func hiddenBarsAreNotDrawn() async throws {
        let scene = Scene(voice: 0.3) { $0.begin() }
        let (host, panel) = panel(scene)
        defer { panel.close() }
        @MainActor func moves() async throws -> Bool {
            let before = scene.stage.bars.bars
            try await Task.sleep(for: .milliseconds(50))
            return scene.stage.bars.bars != before
        }
        try await waitForLayout(in: host) { scene.stage.bars.bars[5].height > 4 }
        scene.meter.silence()
        #expect(try await moves(), "They fall while the shape is up")
        scene.stage.open = false
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await !moves())
        scene.stage.open = true
        scene.model.finishing()
        try await Task.sleep(for: .milliseconds(40))
        #expect(try await moves(), "The sweep runs")
        scene.model.hide()
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await !moves())
    }

    private func value(of node: AnyObject?) -> String? {
        let value: Any? = node?.accessibilityValue?()
        return value as? String
    }

    @Test func voiceOverGetsTheStateAndTheButtons() async throws {
        try await withInterface(in: .english) {
            let scene = Scene(.bottom, over: true) {
                $0.begin()
                Self.said($0, "Move it to ", "Monday")
            }
            let (host, window) = scene.host()
            defer { window.contentView = nil }
            try await waitForLayout(in: host) { accessibilityNode("dictation-done", in: host) != nil }
            let bar = try #require(accessibilityNode("dictation-bar", in: host))
            #expect(bar.accessibilityLabel?() == "Listening" && value(of: bar) == "Move it to Monday")
            let (cancel, done) = ("dictation-cancel", "dictation-done")
            #expect(try #require(accessibilityNode(cancel, in: host)).accessibilityLabel?() == "Cancel")
            #expect(try #require(accessibilityNode(done, in: host)).accessibilityLabel?() == "Done")
        }
    }

    @Test func theWindowTakesNeitherFocusNorClicksAndShowsOverFullScreenApps() {
        let panel = DictationBarController.overlay(size: DictationBarController.canvas)
        #expect(!panel.canBecomeKey && !panel.canBecomeMain && panel.ignoresMouseEvents)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(panel.collectionBehavior.contains([.canJoinAllSpaces, .fullScreenAuxiliary]))
        #expect(!panel.collectionBehavior.contains(.stationary))
        let area = CGRect(x: 100, y: 70, width: 1_440, height: 800)
        let window = DictationBarController.frame(in: area)
        let shape = CGRect(x: 266, y: 346, width: 108, height: 34)
        let screen = DictationBarController.onScreen(shape, in: window)
        #expect(screen == CGRect(x: 820 - 54, y: 86, width: 108, height: 34), "16 above the Dock, in the middle")
    }

    // MARK: Pictures

    private struct Sheet: View {
        let rows: [[(width: CGFloat, height: CGFloat, view: AnyView)]]

        var body: some View {
            VStack(spacing: 0) {
                ForEach(rows.indices, id: \.self) { row in
                    HStack(spacing: 0) {
                        ForEach(rows[row].indices, id: \.self) { column in
                            rows[row][column].view.frame(
                                width: rows[row][column].width, height: rows[row][column].height)
                        }
                    }
                }
            }
            .background(Color(red: 0xcf / 255, green: 0xd3 / 255, blue: 0xdb / 255))
            .environment(\.forceReduceMotion, true)
        }
    }

    // Only for looking at: they check nothing and keep the main actor from other tests for half a second.
    @Test(.enabled(if: savesPictures)) func picturesInEnglish() async throws { try await pictures(in: .english) }
    @Test(.enabled(if: savesPictures)) func picturesInChinese() async throws { try await pictures(in: .chinese) }
    private nonisolated static let savesPictures =
        ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil

    /// Every state of the board, for a look next to it.
    private func pictures(in language: AppLanguage) async throws {
        try await withInterface(in: language) {
            func t(_ chinese: String, _ english: String) -> String { L10n.text(chinese, english) }
            @MainActor func ended(_ phase: DictationModel.Phase) -> Scene {
                Scene {
                    $0.begin()
                    $0.show(phase)
                }
            }
            @MainActor func waiting(_ seconds: TimeInterval) -> Scene {
                Scene {
                    $0.begin()
                    $0.finishing(at: Date().addingTimeInterval(-seconds))
                }
            }
            let checking = Scene { model in
                model.begin()
                model.finishing()
                _ = model.takeTextForInsertion(.init(text: "Hello", ended: true, id: model.id))
                model.waitForReview(id: model.id)
                model.reviewStatus(.checking, id: model.id)
            }
            let silent = Scene {
                $0.begin(at: Date().addingTimeInterval(-9))
                $0.sound(level: 0, at: Date().addingTimeInterval(-9))
            }
            let changes = DictationChanges(
                spoken:
                    "So, um, the first round went well. Four of the five people that we asked finished like without help. Uh, second, the finish page is too long.",
                text:
                    "The first round went well. Four of the five people we asked finished without help. Second, the finish page is too long."
            )
            let changed = Scene {
                $0.begin()
                $0.offer(changes, spoken: "", restorable: true)
            }
            let card = Scene {
                $0.begin()
                $0.offer(changes, spoken: "", restorable: true)
                $0.openChanges()
            }
            let quiet = Scene(.bottom) {
                $0.begin(at: Date().addingTimeInterval(-9))
                $0.sound(level: 0, at: Date().addingTimeInterval(-9))
            }
            let longest = Scene(over: true) {
                $0.begin(at: Date().addingTimeInterval(-3_725))
                $0.sound(level: 0, at: Date().addingTimeInterval(-3_725))
            }
            let working = Scene {
                $0.begin(.task)
                $0.handling()
            }
            let taskCanceled = Scene {
                $0.begin(.task)
                $0.cancel()
            }
            let rewrite = DictationChanges(spoken: "move all of this", text: "Something else entirely")
            let rewritten = Scene { $0.offer(rewrite, spoken: "", restorable: true) }
            let notRestored = Scene {
                $0.offer(rewrite, spoken: "", restorable: true)
                $0.showRestoreFailed()
            }
            let firm = t("我们把会改到周一上午", "Let’s move the review to ")
            let loose = t("十点", "Monday")
            let long = t(
                "我们把评审会改到周一上午十点，再订一下十二楼那间大一点的会议室，这样整个团队都能一起参加，另外请大家先把初稿看一遍，",
                "Let’s move the review to Monday at ten, and book the bigger room on the 12th floor so the whole team ")
            let row: CGFloat = 94
            @MainActor func cell(_ scene: Scene, _ width: CGFloat = 280, _ height: CGFloat = row) -> (
                CGFloat, CGFloat, AnyView
            ) {
                (width, height, AnyView(scene.view))
            }
            let voice: Float = 0.075
            let rows = [
                [
                    cell(Scene(voice: voice) { $0.begin() }), cell(Scene(over: true, voice: voice) { $0.begin() }),
                    cell(Scene(voice: voice) { $0.begin(at: Date().addingTimeInterval(-43)) }), cell(silent),
                ],
                [
                    cell(Scene(.bottom) { $0.begin() }, 360, 150),
                    cell(
                        Scene(.bottom, voice: voice) {
                            $0.begin()
                            Self.said($0, firm, loose)
                        }, 360, 150),
                    cell(
                        Scene(.bottom, over: true, voice: voice) {
                            $0.begin(at: Date().addingTimeInterval(-72))
                            Self.said($0, long, t("可以吗", "can join"))
                        }, 400, 150),
                ],
                [cell(waiting(0)), cell(waiting(5)), cell(checking), cell(ended(.pasted))],
                [
                    cell(Scene(voice: voice) { $0.begin(.task) }), cell(ended(.canceled)), cell(ended(.copied)),
                    cell(ended(.failed)),
                ],
                [
                    cell(ended(.reviewFailed)), cell(ended(.unheard)), cell(ended(.pasteUnconfirmed)), cell(changed),
                ],
                [
                    cell(card, 520, 240), cell(ended(.polishFailed), 300), cell(ended(.deliveryFailed), 300),
                ],
                // Not on the board.
                [
                    cell(quiet, 360, 150),
                    cell(
                        Scene(.bottom, voice: voice) {
                            $0.begin()
                            Self.said($0, String(long.prefix(language == .chinese ? 30 : 60)))
                        }, 360, 150),
                    cell(longest, 400, 150),
                ],
                [cell(working), cell(taskCanceled), cell(rewritten), cell(notRestored)],
            ]
            let size = CGSize(width: 1_120, height: row * 5 + 150 * 2 + 240)
            let host = NSHostingView(rootView: Sheet(rows: rows).frame(width: size.width, height: size.height))
            host.sizingOptions = []
            let window = NSWindow(
                contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered,
                defer: false)
            window.contentView = host
            defer { window.contentView = nil }
            host.layoutSubtreeIfNeeded()
            try renderPreview("overlay-states-\(language == .chinese ? "zh" : "en")", in: host)
        }
    }
}
