import AppKit
import OpenHootContracts
import Synchronization
import Testing

@testable import OpenHootDesktop

@MainActor
struct TaskScreenReaderTests {
    // AX application handles stand in for elements. The original page is 11, the editor is 12.
    // These identities belong to the same simulated browser process.
    private func origin(
        _ privacy: FieldPrivacy = .standard, webArea: Bool = false,
        current: @escaping @Sendable () -> pid_t? = { 12 }, settled: FieldPrivacy = .standard
    ) -> CaptureOrigin {
        let first: pid_t = webArea ? 11 : 12
        let field = TextInsertion.FocusedField(
            pid: 1, secure: false, initial: { _ in AXUIElementCreateApplication(first) },
            read: { _ in current().map { AXUIElementCreateApplication($0) } },
            classify: { element in
                guard let element else { return .init(privacy: .unknown) }
                if CFEqual(element, AXUIElementCreateApplication(first)) {
                    return .init(privacy: privacy, isWebArea: webArea)
                }
                return .init(privacy: settled)
            })
        return CaptureOrigin(pid: 1, field: Task { field })
    }

    private let context = TaskScreenReader.Read(
        screen: TaskScreen(app: "Browser", bundleID: nil, window: nil, focused: "text_field", selection: nil),
        pid: 1, frame: nil)

    @Test func voicePageIdentityNeverTurnsIntoAFieldOrFollowsANewRecipient() async {
        let field = await origin(.unknown, webArea: true, current: { 11 }).field.value
        #expect(await field.currentVoicePage() != nil)
        #expect(await field.privacy == .unknown)
        #expect(await field.readScreen { _ in true } == nil)
        #expect(await !field.stillCurrent())
        let other = await origin(.unknown, webArea: true, current: { 12 }).field.value
        #expect(await other.currentVoicePage() == nil)
        for privacy: FieldPrivacy in [.sensitive, .unknown, .standard] {
            let unverified = await origin(privacy).field.value
            #expect(await unverified.currentVoicePage() == nil)
        }
    }

    @Test func screenReadUsesTheBoundElementEvenIfAnotherControlIsFocused() async {
        let field = TextInsertion.FocusedField(
            pid: 11, secure: false, initial: { AXUIElementCreateApplication($0) },
            read: { _ in AXUIElementCreateApplication(22) }, classify: { _ in .init(privacy: .standard) })
        let snapshot = context
        let read = await field.readScreen { element in
            CFEqual(element, AXUIElementCreateApplication(11)) ? snapshot : nil
        }
        #expect(read?.screen == snapshot.screen)
    }

    // The editor sits in a frame. Its containing page can change while the frame stays focused.
    private nonisolated static func framePage(
        of editor: AXUIElement, matching original: AXUIElement, current: pid_t?
    ) -> AXUIElement? {
        let frame = AXUIElementCreateApplication(13)
        let result = AppElements.ancestry(
            of: editor, matching: original,
            role: { CFEqual($0, editor) ? kAXTextAreaRole : "AXWebArea" },
            attributes: { _ in [kAXRoleAttribute] },
            parent: { element in
                if CFEqual(element, editor) { return frame }
                if CFEqual(element, frame), let current { return AXUIElementCreateApplication(current) }
                return nil
            })
        guard case .web(let page) = result else { return nil }
        return page
    }

    @Test func anEmbeddedEditorCanSettleOnceForScreenContextOnly() async {
        let page = origin(.unknown, webArea: true)
        var events: [String] = []
        let snapshot = context
        await TaskScreenReader.deliver(
            from: page, active: { true },
            retry: {
                events.append("retry")
                return true
            },
            webArea: { Self.framePage(of: $0, matching: $1, current: 11) },
            read: { field in
                await field.readScreen { element in
                    CFEqual(element, AXUIElementCreateApplication(12)) ? snapshot : nil
                }
            },
            picture: { _ in
                events.append("picture")
                return Data([1])
            },
            mayRecord: { true },
            send: { screen, image in
                #expect(screen == context.screen)
                events.append(image == nil ? "text" : "image")
            })
        #expect(events == ["retry", "text", "picture", "image"])
        #expect(await page.privacy == .unknown)
        let inserted = await page.field.value.replace(
            "words", allowed: { true },
            write: { _, _, _ in
                Issue.record("A screen retry cannot bind a write")
                return .unsupported
            })
        #expect(!inserted)
    }

    @Test func noRetryForSensitiveOrInconclusiveFocus() async {
        for source in [origin(.sensitive), origin(.sensitive, webArea: true), origin(.unknown)] {
            await TaskScreenReader.deliver(
                from: source, active: { true },
                retry: {
                    Issue.record("Unexpected retry")
                    return true
                },
                read: { _ in context }, picture: { _ in Data([1]) }, mayRecord: { true },
                send: { _, _ in Issue.record("Unexpected screen context") })
        }
    }

    @Test func liveFramesAreDeliveredOnlyAfterRecheckingTheWholeSample() async {
        enum Change: CaseIterable { case none, focus, permission, window, failed, textOnly }
        for change in Change.allCases {
            let control = Mutex<pid_t>(12)
            let source = origin(current: { control.withLock { $0 } })
            var permission = change != .textOnly
            var captured = false
            var samples = 0
            await TaskScreenReader.deliver(
                from: source, live: true, active: { true }, retry: { false },
                read: { _ in
                    if change == .window, captured {
                        var other = context.screen
                        other.window = "Different window"
                        return .init(screen: other, pid: context.pid, frame: context.frame)
                    }
                    return context
                },
                picture: { _ in
                    captured = true
                    if change == .focus { control.withLock { $0 = 22 } }
                    if change == .permission { permission = false }
                    return change == .failed ? nil : Data([1])
                },
                mayRecord: { permission },
                send: { _, image in
                    samples += 1
                    #expect((image == nil) == (change == .textOnly))
                })
            #expect(samples == (change == .none || change == .textOnly ? 1 : 0))
            #expect(captured == (change != .textOnly))
        }
        let size = WindowPictures.fitted(width: 3840, height: 2160, limit: WindowPictures.liveSide)
        #expect(size.width == 1024 && size.height == 576)
    }

    @Test func failedOrUnsafeRetryDoesNotReadTheScreen() async {
        enum Failure: CaseIterable {
            case request, stillPage, missingFocus, unknown, sensitive, wrongTab, missingAncestor, changedApp
        }
        for failure in Failure.allCases {
            var active = true
            var attempts = 0
            let source = origin(
                .unknown, webArea: true,
                current: {
                    switch failure {
                    case .missingFocus: nil
                    case .stillPage: 11
                    default: 12
                    }
                },
                settled: failure == .unknown ? .unknown : failure == .sensitive ? .sensitive : .standard)
            await TaskScreenReader.deliver(
                from: source, active: { active },
                retry: {
                    attempts += 1
                    if failure == .changedApp { active = false }
                    return failure != .request
                },
                webArea: { editor, original in
                    let current: pid_t? = failure == .missingAncestor ? nil : failure == .wrongTab ? 22 : 11
                    return Self.framePage(of: editor, matching: original, current: current)
                },
                read: { _ in
                    Issue.record("Unexpected screen read")
                    return context
                },
                picture: { _ in Data([1]) }, mayRecord: { true },
                send: { _, _ in Issue.record("Unexpected screen context") })
            #expect(attempts == 1)
        }
    }

    @Test func recheckTheGenerationPageAndFieldBeforeEachSend() async {
        enum Change: CaseIterable {
            case generationDuringRead, focusDuringRead, pageDuringRead
            case generationDuringImage, focusDuringImage, pageDuringImage, permissionDuringImage
        }
        for change in Change.allCases {
            let control = Mutex<pid_t>(12)
            let page = Mutex<pid_t>(11)
            let inBrowser = change == .pageDuringRead || change == .pageDuringImage
            let source = origin(
                inBrowser ? .unknown : .standard, webArea: inBrowser, current: { control.withLock { $0 } })
            var active = true
            var permitted = true
            var sent = 0
            await TaskScreenReader.deliver(
                from: source, active: { active },
                retry: {
                    #expect(inBrowser)
                    return true
                },
                webArea: { Self.framePage(of: $0, matching: $1, current: page.withLock { $0 }) },
                read: { _ in
                    if change == .generationDuringRead { active = false }
                    if change == .focusDuringRead { control.withLock { $0 = 13 } }
                    if change == .pageDuringRead { page.withLock { $0 = 22 } }
                    return context
                },
                picture: { _ in
                    if change == .generationDuringImage { active = false }
                    if change == .focusDuringImage { control.withLock { $0 = 13 } }
                    if change == .pageDuringImage { page.withLock { $0 = 22 } }
                    if change == .permissionDuringImage { permitted = false }
                    return Data([1])
                },
                mayRecord: { permitted },
                send: { _, image in
                    #expect(image == nil)
                    sent += 1
                })
            let changedBeforeText = [.generationDuringRead, .focusDuringRead, .pageDuringRead].contains(change)
            #expect(sent == (changedBeforeText ? 0 : 1))
        }
    }

    @Test func chromeDecorationsCanIdentifyOneExactPageWithoutBroadeningOtherMatches() {
        let frame = CGRect(x: 10, y: 12, width: 1000, height: 800)
        let decorated = "Board - High memory usage - 1.1 GB - Google Chrome (Incognito)"
        let windows = [(frame, "Other" as String?), (frame, "Board" as String?)]
        func match(_ title: String, extra: String? = nil, chrome: Bool = true) -> Int? {
            let candidates = windows + (extra.map { [(frame, $0 as String?)] } ?? [])
            return WindowPictures.closest(
                candidates, to: frame, title: title,
                requireUniqueMatch: true, chrome: chrome)
        }
        #expect(match(decorated) == 1)
        #expect(match("Board - Google Chrome") == 1)
        #expect(match(decorated, chrome: false) == nil)
        #expect(match(decorated, extra: "Board") == nil)
        #expect(match(decorated, extra: decorated) == nil)
        #expect(match("Board - Private - Google Chrome") == nil)
        #expect(match("Board - Browser") == nil)
        #expect(match("Board game - Google Chrome") == nil)
        let app = RunningApp(pid: 1, name: "Chrome", bundleID: "com.google.Chrome")
        #expect(
            WindowPictures.sameTitle(
                decorated, "Board - High memory usage - 987 MB - Google Chrome (Incognito)", in: app))
        #expect(!WindowPictures.sameTitle(decorated, "Other - Google Chrome", in: app))
    }

    @Test func chromeProfileLabelsMustResolveToOneExactWindow() {
        let frame = CGRect(x: 10, y: 12, width: 1000, height: 800)
        let title = "Board - High memory usage - 1.2 GB - Google Chrome - Team A"
        func match(_ title: String, extra: String? = nil, chrome: Bool = true) -> Int? {
            var windows: [(CGRect, String?)] = [(frame.offsetBy(dx: 150, dy: 0), "Board"), (frame, "Board")]
            if let extra { windows.append((frame, extra)) }
            return WindowPictures.closest(
                windows, to: frame, title: title, requireUniqueMatch: true, chrome: chrome)
        }
        #expect(match(title) == 1)
        #expect(match("Board - Google Chrome - Team A") == 1)
        #expect(match("Board - Memory usage - 1,1 GB - Google Chrome - Team A") == 1)
        #expect(match(title, chrome: false) == nil)
        #expect(match(title, extra: "Board") == nil)
        #expect(match(title, extra: title) == nil)
        #expect(match("Board game - Google Chrome - Team A") == nil)
        #expect(match("Board - Google Chrome - Team A - Extra") == nil)
        #expect(match("Board - Google Chrome - ") == nil)
        #expect(match("Board - Google Chrome - A\nB") == nil)
        #expect(match("Board - Google Chrome - Team A - Google Chrome - Team B") == nil)
    }

    @Test func chromeProfileChangesInvalidateTheBoundView() {
        let app = RunningApp(pid: 1, name: "Chrome", bundleID: "com.google.Chrome")
        let title = "Board - High memory usage - 1.2 GB - Google Chrome - Team A"
        #expect(WindowPictures.sameTitle(title, "Board - Memory usage - 987 MB - Google Chrome - Team A", in: app))
        #expect(WindowPictures.sameTitle(title, "Board - Google Chrome - Team A", in: app))
        #expect(!WindowPictures.sameTitle(title, "Board - Google Chrome - Team B", in: app))
        #expect(!WindowPictures.sameTitle(title, "Board - Google Chrome", in: app))
        #expect(!WindowPictures.sameTitle(title, "Board - Google Chrome (Incognito)", in: app))
        #expect(!WindowPictures.sameTitle(title, "Other - Google Chrome - Team A", in: app))
    }

    @Test func onlyAnUnmatchedWindowCanRequestAReadOnlyRetry() {
        let frame = CGRect(x: 10, y: 12, width: 1000, height: 800)
        func retry(_ names: [String], title: String? = "Board - Google Chrome - Team A") -> Bool {
            do {
                _ = try WindowPictures.resolve(
                    names.map { (frame, $0) }, to: frame, title: title, requireUniqueMatch: true, chrome: true)
                return false
            } catch {
                return (error as? WindowPictureFailure)?.mayRetrySelection == true
            }
        }
        #expect(retry([]))
        #expect(retry(["Loading"]))
        #expect(!retry(["Board"]))
        #expect(!retry(["Board", "Board"]))
        #expect(!retry(["Other", "Loading"]))
        #expect(!retry(["Board"], title: nil))
        #expect(!WindowPictureFailure.notAllowed.mayRetrySelection)
        #expect(!WindowPictureFailure.unverifiedWindow.mayRetrySelection)
    }

    @Test func anImageRetryRequiresTheOriginalChromeWindowAndDocument() throws {
        let frame = CGRect(x: 10, y: 12, width: 1000, height: 800)
        let title = "Board - Google Chrome - Work"
        func target(
            _ name: String, id: CGWindowID? = 11, pid: pid_t = 21,
            document: String? = "https://example.org/game", offset: CGFloat = 0
        ) -> WindowPictures.ChromeWindow? {
            WindowPictures.ChromeWindow(
                app: RunningApp(pid: pid, name: "Chrome", bundleID: "com.google.Chrome"),
                id: id, title: name, frame: frame.offsetBy(dx: offset, dy: 0), document: document)
        }
        let original = try #require(target(title))
        #expect(target("Board - High memory usage - 1.2 GB - Google Chrome - Work") == original)
        #expect(target("Board - Google Chrome - Home") != original)
        #expect(target("Other - Google Chrome - Work") != original)
        #expect(target(title, id: 12) != original)
        #expect(target(title, pid: 22) != original)
        #expect(target(title, offset: 1) != original)
        #expect(target(title, document: "https://example.org/other") != original)
        #expect(target(title, id: nil) == nil)
        #expect(target(title, document: nil) == nil)
        #expect(target(title, document: "") == nil)
    }

    @Test func liveChromeSamplesTolerateBadgeChangesOnlyWithinTheSameProfile() async {
        for changeProfile in [false, true] {
            var captured = false
            var sent = false
            await TaskScreenReader.deliver(
                from: origin(), live: true, active: { true }, retry: { false },
                read: { _ in
                    var screen = context.screen
                    screen.bundleID = "com.google.Chrome"
                    let profile = captured && changeProfile ? "Home" : "Work"
                    let extra = captured ? " - Memory usage - 929 MB" : ""
                    screen.window = "Board\(extra) - Google Chrome - \(profile)"
                    return .init(screen: screen, pid: context.pid, frame: context.frame)
                },
                picture: { _ in
                    captured = true
                    return Data([1])
                },
                mayRecord: { true },
                send: { _, image in sent = image == Data([1]) })
            #expect(captured)
            #expect(sent == !changeProfile)
        }
    }

    @Test func screenPicturesRequireOneWindowWithTheSameTitleAndFrame() {
        let frame = CGRect(x: 20, y: 100, width: 720, height: 640)
        let near = frame.offsetBy(dx: 1, dy: 1)
        func match(_ windows: [(CGRect, String?)], title: String? = "Message") -> Int? {
            WindowPictures.closest(windows, to: frame, title: title, requireUniqueMatch: true)
        }
        #expect(match([(frame, "Other"), (near, "Message")]) == 1)
        #expect(match([(frame, "Message"), (near, "Message")]) == nil)
        #expect(match([(frame, "Other")]) == nil)
        #expect(match([(frame.offsetBy(dx: 200, dy: 0), "Message")]) == nil)
        #expect(match([(frame, nil)], title: nil) == nil)
    }
}
