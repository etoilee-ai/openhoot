import AppKit
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface

@MainActor
struct VisibleBodyTests {
    @Test func previewContextFollowsLunaProofreadingAcrossNormalLaunches() throws {
        let id = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: id))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(id)
        defer {
            defaults.removePersistentDomain(forName: id)
            try? FileManager.default.removeItem(at: root)
        }
        func build(_ environment: String) throws -> Bundle {
            let url = root.appendingPathComponent(environment + ".bundle")
            let contents = url.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
            let info = ["OpenHootEnvironment": environment, "CFBundleIdentifier": "test.\(id).\(environment)"]
            let data = try PropertyListEncoder().encode(info)
            try data.write(to: contents.appendingPathComponent("Info.plist"))
            return try #require(Bundle(url: url))
        }
        let preview = try build("preview")
        AppPreferences.applyProofreadingDefaults(in: defaults)
        #expect(AppPreferences.mayExtractVisibleBody(in: defaults, bundle: preview))
        #expect(!AppPreferences.parallelProofreadingRequested(in: defaults, bundle: preview))
        defaults.set(true, forKey: "openhoot.parallelProofreading")
        #expect(AppPreferences.parallelProofreadingRequested(in: defaults, bundle: preview))
        #expect(!AppPreferences.parallelProofreadingRequested(in: defaults))
        #expect(!AppPreferences.mayReadFrontWindow(in: defaults, bundle: preview))
        defaults.set(true, forKey: "openhoot.windowOCR")
        #expect(AppPreferences.mayReadFrontWindow(in: defaults, bundle: preview))
        for environment in ["development", "production"] {
            let other = try build(environment)
            #expect(!AppPreferences.parallelProofreadingRequested(in: defaults, bundle: other))
            #expect(!AppPreferences.mayExtractVisibleBody(in: defaults, bundle: other))
            #expect(!AppPreferences.mayReadFrontWindow(in: defaults, bundle: other))
        }

        let next = try #require(UserDefaults(suiteName: id))
        AppPreferences.applyProofreadingDefaults(in: next)
        #expect(AppPreferences.mayExtractVisibleBody(in: next, bundle: preview))
        AppPreferences.setProofreading(false, in: next)
        #expect(!AppPreferences.mayReadFrontWindow(in: next, bundle: preview))
        #expect(!AppPreferences.mayExtractVisibleBody(in: next, bundle: preview))
        AppPreferences.setProofreading(true, in: next)
        #expect(AppPreferences.mayExtractVisibleBody(in: next, bundle: preview))
        next.set(false, forKey: AppPreferences.lunaDictationReviewKey)
        #expect(!AppPreferences.mayExtractVisibleBody(in: next, bundle: preview))
    }

    @Test func windowIncludesHeadingAndDraftBeyondTheColumnLimit() {
        let lines = ["星雨🌱", "Project Arbor"] + (1...120).map { "Message \($0)" } + ["星语，你好。"]
        #expect(VisibleBody.window(lines) == lines)
        #expect(AstraWordReviewExchange.validContext(VisibleBody.window(lines)))
        let large = String(repeating: "猫", count: VisibleBody.windowBytes / 3)
        #expect(VisibleBody.window(["A", large, "extra"]) == ["A", large])
        #expect(!AstraWordReviewExchange.validContext(["A", large, "extra"]))
    }

    @Test(arguments: [true, false])
    func onlyFramesCapturedDuringRecordingCanFinishDuringASR(_ cancel: Bool) async {
        let frame = DictationContextReader.WindowFrame()
        let ready = AsyncStream<Void>.makeStream()
        let finish = AsyncStream<Void>.makeStream()
        let body = TemporaryDictionary(
            enabled: { true }, frame: frame,
            extract: { _ in
                Issue.record("Do not start a new extraction after release")
                return []
            },
            read: {
                frame.captured = true
                ready.continuation.finish()
                for await _ in finish.stream {}
                return .init(lines: ["Window title"], frontmost: { true }, isCurrent: { true })
            })
        body.recordingStarted()
        let work = body.work
        for await _ in ready.stream {}
        var delivered = false
        body.seal { terms in
            #expect(terms == nil)
            delivered = true
        }
        #expect(delivered && frame.sealed && body.lines().isEmpty)
        if cancel { body.cancel() }
        finish.continuation.finish()
        await work?.value
        #expect(await body.verifiedLines() == (cancel ? [] : ["Window title"]))
        #expect(body.extraction == nil)
    }

    @Test func timestampsAndMentionsDoNotHideNamesFromEitherReader() {
        let rows = [
            "qinlan | 16:23", "Mera Dev 研发群，请 @Example 邀请你。",
            "项目=KiteDeck#421", "Folder/KiteDeck", "KiteDeck_User + C++", "１２３４",
            "LongMixedCaseProductIdentifierAndVersion2028",
        ]
        let labels = rows.enumerated().map { (CGFloat(-$0.offset), $0.element) }
        #expect(VisibleBody.nearest(labels) == rows)
        #expect(VisibleBody.nearest([(0, rows.reversed().joined(separator: "\n"))]) == rows)
    }

    @Test func bodyContentDoesNotVetoThisOrNeighboringLines() {
        let rows = [
            "Arbor", "Fake verification code 123456", "示例验证码 456123", "Willow",
            "Call +1 202 555 0123", "mail@example.invalid", "https://example.invalid",
            "API KEY", "test-only sample", "密码", "End",
        ]
        #expect(VisibleBody.nearest(rows.enumerated().map { (CGFloat(-$0.offset), $0.element) }) == rows)
    }

    @Test func sidebarsAndOtherEditorsCannotBecomeBodyText() {
        for role in [kAXOutlineRole, "AXSourceList", kAXTextFieldRole] {
            #expect(DictationContextReader.blocksRead(role: role, editable: false))
        }
        for subrole in ["AXSidebar", "AXSourceList", "AXLandmarkNavigation", kAXSecureTextFieldSubrole] {
            #expect(DictationContextReader.blocksRead(role: kAXGroupRole, editable: false, subrole: subrole))
        }
    }

    @Test func boundsApplyToCompleteUnicodeLinesAcrossTheWholeBody() {
        let line = String(repeating: "标题", count: 250)
        let rows = (0..<48).map { (CGFloat(-$0), String($0) + line) }
        let result = VisibleBody.nearest(rows)
        #expect(result.count == 10)
        #expect(result == rows.prefix(10).map { $0.1 })
        #expect(AstraWordReviewExchange.validContext(result))
        let full = String(repeating: "x", count: VisibleBody.maxBytes)
        #expect(VisibleBody.nearest([(10, full), (9, "extra")]) == [full])
        #expect(VisibleBody.nearest([(10, full + "x"), (9, "short")]) == ["short"])
    }

    @Test func aReadStillPendingAtReleaseCannotSupplyContextLater() async {
        let started = AsyncStream<Void>.makeStream()
        let wait = AsyncStream<Void>.makeStream()
        let body = TemporaryDictionary(
            enabled: { true },
            read: {
                started.continuation.finish()
                for await _ in wait.stream {}
                return .init(lines: ["Meet Mashreq"], frontmost: { true }, isCurrent: { true })
            })
        for await _ in started.stream {}
        #expect(body.phase == .reading)
        let running = body.work
        body.seal()
        #expect(body.verification == nil && body.lines().isEmpty)
        wait.continuation.finish()
        await running?.value
        #expect(body.lines().isEmpty)
    }

    @Test func revalidatesLocalLinesAtReleaseWithoutStartingAnotherRead() async {
        final class State {
            var reads = 0
            var checks = 0
        }
        let state = State()
        let started = AsyncStream<Void>.makeStream()
        let wait = AsyncStream<Void>.makeStream()
        let body = TemporaryDictionary(
            enabled: { true },
            read: {
                state.reads += 1
                return .init(
                    lines: ["青岚和 Emirates NBD"], frontmost: { true },
                    isCurrent: {
                        state.checks += 1
                        if state.checks == 2 {
                            started.continuation.finish()
                            for await _ in wait.stream {}
                        }
                        return true
                    })
            })
        await body.work?.value
        #expect(body.phase == .ready && body.lines().isEmpty)
        body.seal()
        for await _ in started.stream {}
        #expect(body.lines().isEmpty)
        body.seal()
        wait.continuation.finish()
        await body.verification?.value
        #expect(state.reads == 1 && state.checks == 2)
        #expect(body.lines() == ["青岚和 Emirates NBD"])
        body.cancel()
        #expect(body.lines().isEmpty)
    }

    @Test func distinguishesUnavailableAndReadyBodyText() async {
        for (lines, expected): ([String]?, TemporaryDictionary.Phase) in [
            (nil, .unavailable), ([], .unavailable), (["明天再来"], .ready),
        ] {
            let body = TemporaryDictionary(
                enabled: { true },
                read: {
                    guard let lines else { return nil }
                    return .init(lines: lines, frontmost: { true }, isCurrent: { true })
                })
            await body.work?.value
            body.seal()
            await body.verification?.value
            #expect(body.phase == expected)
            #expect(body.lines() == (lines ?? []))
        }
    }

    @Test func losingFocusOrPermissionAtReleasePermanentlyDropsTheBody() async {
        final class State {
            var frontmost = true
            var permitted = true
        }
        for revoke in [true, false] {
            let state = State()
            let body = TemporaryDictionary(
                enabled: { state.permitted },
                read: {
                    .init(lines: ["请青岚确认"], frontmost: { state.frontmost }, isCurrent: { true })
                })
            await body.work?.value
            #expect(body.phase == .ready)
            state.permitted = !revoke
            state.frontmost = revoke
            body.seal()
            state.permitted = true
            state.frontmost = true
            #expect(body.verification == nil)
            #expect(body.phase == .focusChanged)
            #expect(body.lines().isEmpty)
        }
    }
}
