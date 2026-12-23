import AppKit
import OpenHootContracts
import OpenHootInterface
import Testing

@testable import OpenHootDesktop
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct DictationReviewTests {
    private let sample = "我先把交互原形发给小舟，确认后再同步到飞叔群里。"
    private let final = "我先把交互原型发给小周，确认后再同步到飞书群里！"
    private let approved = "我先把交互原型发给小舟，确认后再同步到飞书群里。"

    @Test func localReviewDoesNotGrantAstraPermission() throws {
        let name = "OpenHoot.DictationReviewTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: AppPreferences.reviewDictationKey)
        func permits(_ privacy: FieldPrivacy, stereo: Bool = false, supported: Bool = true) -> Bool {
            AppPreferences.mayReviewWithAstra(
                sensitive: privacy.requiresPrivateDictation, systemAudio: stereo, supported: supported,
                defaults: defaults)
        }
        #expect(!permits(.standard))
        #expect(!AppPreferences.autoReplaceAstra(in: defaults))
        defaults.set(true, forKey: AppPreferences.astraDictationReviewKey)
        #expect(permits(.standard))
        #expect(AppPreferences.autoReplaceAstra(in: defaults))
        defaults.set(false, forKey: AppPreferences.autoReplaceAstraKey)
        #expect(!AppPreferences.autoReplaceAstra(in: defaults) && permits(.standard))
        defaults.set(true, forKey: AppPreferences.autoReplaceAstraKey)
        #expect(!permits(.unknown))
        #expect(!permits(.sensitive))
        #expect(!permits(.standard, stereo: true))
        #expect(!permits(.standard, supported: false))
        defaults.set(false, forKey: AppPreferences.astraDictationReviewKey)
        #expect(!permits(.standard))
        #expect(!AppPreferences.autoReplaceAstra(in: defaults))
    }

    private func scored(_ text: String, id: String = "id", score: Double = 0.9) -> DictationTranscript {
        var value = DictationTranscript(text: text, ended: true, id: id)
        value.reviewRisk = .init(score: score, suspects: [])
        if value.reviewRisk?.shouldReview == true { value.reviewTranscript = text }
        return value
    }

    @Test func automaticReviewFramesTheOriginalThenShowsTheEditsAndOneUndo() async throws {
        let draft = "我觉得 Celia Murphy 和 Sofia Rona 的演技都特别好。"
        let revised = "我觉得 Cillian Murphy 和 Saoirse Ronan 的演技都特别好。"
        let scene = ReviewScene(text: draft)
        let pause = PreviewPause()
        let review = DictationReviewController(
            surface: scene,
            copy: { _ in
                Issue.record("Unexpected clipboard write")
                return false
            }, previewPause: pause.wait)
        defer {
            pause.resume()
            review.dismiss()
        }
        let history = OpenHootInputHistory()
        history.record(draft, id: "id")
        var statuses = [DictationReviewStatus]()
        try scene.save("auto-before")
        review.begin(
            id: "id", original: draft,
            astra: { _ in
                #expect(scene.onInput != nil)
                return .init(edits: [
                    .init(original: "Celia Murphy", replacement: "Cillian Murphy"),
                    .init(original: "Sofia Rona", replacement: "Saoirse Ronan"),
                ])
            }, autoReplace: { true }, report: { statuses.append($0) },
            didChange: { history.revise(id: "id", from: $0, to: $1) })
        review.delivered(id: "id", editor: .local(scene.input, start: 0) { _ in true })
        review.finished(scored(draft))
        try await scene.wait { pause.waiting }
        let preview = try #require(scene.strip)
        #expect(preview.buttons.isEmpty && scene.approve == nil)
        #expect(scene.overlay?.applied == false && scene.overlay?.words.count == 2)
        #expect(scene.input.insertions == 0 && scene.input.string == draft)
        #expect(scene.input.selectedRange() == NSRange(location: draft.utf16.count, length: 0))
        try scene.save("auto-preview")
        pause.resume()
        try await scene.wait { scene.overlay?.applied == true }
        let result = try #require(scene.strip)
        #expect(result.frame == preview.frame)
        #expect(result.buttons.map(\.title) == ["撤销"] && scene.approve == nil)
        #expect(scene.input.string == revised && scene.input.insertions == 1)
        #expect(history.items.map(\.text) == [revised])
        #expect(scene.overlay?.words.count == 2)
        try scene.save("auto-changed")
        scene.overlay?.isHidden = true
        try scene.save("auto-undo")
        result.buttons.first?.performClick(nil)
        try await scene.wait { scene.strip == nil }
        #expect(scene.input.insertions == 2 && scene.input.string == draft)
        #expect(history.items.map(\.text) == [draft])
        #expect(statuses == [.previewing, .applied, .undone])
        #expect(scene.onInput == nil)
    }

    @Test(arguments: ["input", "capture", "setting", "caret", "text", "focus", "new-draft"])
    func automaticPreviewCannotWriteAfterInterruption(_ reason: String) async throws {
        let scene = ReviewScene(text: sample)
        let pause = PreviewPause()
        var result: DictationReviewStatus?
        let review = DictationReviewController(
            surface: scene,
            copy: { _ in
                Issue.record("No automatic copy")
                return false
            }, previewPause: pause.wait)
        defer {
            pause.resume()
            review.dismiss()
        }
        review.begin(
            id: "id", original: sample,
            astra: { _ in .init(edits: [.init(original: "原形", replacement: "原型")]) },
            autoReplace: { pause.permitted }, diagnostic: { result = $0.status },
            didChange: { _, _ in Issue.record("Stale history write") })
        review.delivered(id: "id", editor: .local(scene.input, start: 0) { _ in pause.focused })
        review.finished(scored(sample))
        try await scene.wait { pause.waiting }
        #expect(result == .previewing)
        switch reason {
        case "input": scene.onInput?()
        case "capture": review.dismiss(newRecording: true)
        case "setting": pause.permitted = false
        case "caret": scene.input.setSelectedRange(NSRange(location: 0, length: 0))
        case "text":
            scene.input.string = sample.replacingOccurrences(of: "交互", with: "产品")
            scene.input.setSelectedRange(NSRange(location: sample.utf16.count, length: 0))
        case "focus": pause.focused = false
        default: review.begin(id: "new", original: sample) { _, _ in Issue.record("Wrong target") }
        }
        let expected = scene.input.string
        pause.resume()
        try await scene.wait { pause.finished && scene.strip == nil }
        #expect(scene.input.insertions == 0 && scene.input.string == expected)
        #expect(scene.overlay == nil && scene.onInput == nil)
        if reason == "capture" {
            #expect(result == .newRecording)
        } else if ["caret", "text", "focus"].contains(reason) {
            #expect(result == .stale)
        } else {
            #expect(result == .interrupted)
        }
    }

    @Test func inputWhileWaitingForAstraCancelsEvenIfTheOriginalTextStillMatches() async throws {
        let scene = ReviewScene(text: sample)
        let response = PreviewPause()
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer {
            response.resume()
            review.dismiss()
        }
        var result: DictationReviewStatus?
        review.begin(
            id: "id", original: sample,
            astra: { _ in
                await response.wait()
                return .init(edits: [.init(original: "原形", replacement: "原型")])
            }, autoReplace: { true }, diagnostic: { result = $0.status },
            didChange: { _, _ in Issue.record("Interrupted review changed history") })
        review.delivered(id: "id", editor: .local(scene.input, start: 0) { _ in true })
        review.finished(scored(sample))
        try await scene.wait { response.waiting }
        #expect(result == .checking && scene.strip == nil)
        scene.onInput?()
        response.resume()
        try await scene.wait { response.finished }
        #expect(result == .interrupted && scene.onInput == nil)
        #expect(scene.strip == nil && scene.input.insertions == 0)
    }

    @Test(arguments: ["manual", "monitor", "copy", "undo"])
    func automaticReviewDoesNotWriteWhenItCannotPreviewSafely(_ reason: String) async throws {
        let scene = ReviewScene(text: sample)
        scene.canMonitor = reason != "monitor"
        let review = DictationReviewController(
            surface: scene,
            copy: { _ in
                Issue.record("Automatic copy")
                return false
            },
            previewPause: { Issue.record("Unexpected automatic preview") })
        defer { review.dismiss() }
        let editor = DictationEditor(
            locate: { _, _ in
                .init(anchor: nil, canReplace: reason != "copy", targetPID: 42, canUndo: reason != "undo")
            },
            replace: { _, _ in
                Issue.record("Automatic write")
                return .stale
            },
            confirmsDraft: { _ in true })
        review.begin(
            id: "id", original: sample,
            astra: { _ in .init(edits: [.init(original: "原形", replacement: "原型")]) },
            autoReplace: { reason != "manual" }, didChange: { _, _ in Issue.record("Unexpected history update") })
        review.delivered(id: "id", editor: editor)
        review.finished(scored(sample))
        try await scene.wait { scene.strip != nil }
        #expect(scene.strip?.buttons.first?.title == (reason == "copy" ? "复制修改稿" : "替换"))
        #expect(scene.input.insertions == 0)
    }

    @Test(arguments: [true, false])
    func astraWaitsForBothTheDraftAndRiskBeforeRequestingApproval(deliveryFirst: Bool) async throws {
        let draft = "你要念哪个媒介了吗？"
        let scene = ReviewScene(text: draft)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        var requests = 0
        var reports: [DictationReviewStatus] = []
        let capsule = DictationModel()
        capsule.begin()
        let id = capsule.id
        capsule.finishing()
        var raw = DictationTranscript(text: draft, id: id)
        raw.polishing = true
        _ = try #require(capsule.takeTextForInsertion(raw, reviewing: true))
        let event = scored(draft, id: id)
        let editor = DictationEditor.local(scene.input, start: 0) { _ in true }
        func delivered() {
            capsule.waitForReview(id: id)
            review.delivered(id: id, editor: editor)
        }
        review.begin(
            id: id, original: draft,
            astra: { value in
                requests += 1
                #expect(value.reviewTranscript == draft)
                #expect(capsule.phase == .reviewing && scene.strip == nil)
                return .init(edits: [.init(original: "媒介", replacement: "major")])
            }, diagnostic: { capsule.reviewStatus($0.status, id: $0.id) },
            report: { reports.append($0) }, didChange: { _, _ in })
        if deliveryFirst { delivered() } else { review.finished(event) }
        await Task.yield()
        #expect(requests == 0)
        #expect(capsule.visible && capsule.caption == nil)
        if deliveryFirst { review.finished(event) } else { delivered() }
        review.finished(event)
        try await scene.wait { scene.strip != nil }
        #expect(requests == 1)
        #expect(reports == [.offered])
        #expect(!capsule.visible)
        #expect(scene.input.string == draft)
        #expect(scene.input.insertions == 0)
        try scene.save("astra")
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { scene.input.insertions == 1 }
        #expect(scene.input.string == "你要念哪个major了吗？")
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { scene.input.insertions == 2 }
        #expect(scene.input.string == draft)
        #expect(reports == [.offered, .applied, .undone])
        #expect(!capsule.visible)
    }

    @Test func astraBatchKeepsOneDiagnosticThroughExclusionApprovalAndUndo() async throws {
        let activity = ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 500, topY: 900, screenWidth: 1000))
        let draft = "运行 Capstone 和北风，再看图标。"
        let scene = ReviewScene(text: draft)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        var submitted = false
        review.begin(
            id: "id", original: draft,
            astra: { _ in
                submitted = true
                return .init(
                    edits: [
                        .init(original: "Capstone", replacement: "Capsule"),
                        .init(original: "北风", replacement: "北峰"),
                        .init(original: "图标", replacement: "图表"),
                    ], returnedCount: 4)
            }, submitted: { submitted }, diagnostic: activity.recordDiagnostic, didChange: { _, _ in })
        var event = scored(draft)
        event.reviewRisk = .init(
            score: 0.42, suspects: [.init(startUTF8: 7, endUTF8: 15, risk: 0.36)], englishTermReview: true)
        review.delivered(id: "id", editor: .local(scene.input, start: 0) { _ in true })
        review.finished(event)
        try await scene.wait { activity.astraDiagnostics.first?.highlighted != nil }
        let initial = try #require(activity.astraDiagnostics.first)
        #expect(initial.highlighted == 3)
        #expect(initial.score == 0.42 && initial.englishTerm && initial.submitted)
        #expect(initial.returned == 4 && initial.shown == 3 && initial.applied == 0)
        #expect(initial.status == .offered)
        let strip = try #require(scene.strip)
        strip.buttons.filter { $0.title == "×" }[1].performClick(nil)
        #expect(scene.input.string == draft)
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { scene.input.insertions == 1 }
        #expect(scene.input.string == "运行 Capsule 和北风，再看图表。")
        #expect(activity.astraDiagnostics.first?.applied == 2)
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { scene.input.insertions == 2 }
        #expect(scene.input.string == draft)
        review.dismiss(newRecording: true)
        let entry = try #require(activity.astraDiagnostics.first)
        #expect(activity.astraDiagnostics.count == 1 && entry.date == initial.date)
        #expect(entry.highlighted == 3)
        #expect(entry.status == .undone && entry.shown == 3 && entry.applied == 2)
        #expect(!AstraReviewHistory.details(entry).contains("Capstone"))
        for i in 0..<22 { activity.recordDiagnostic(.init(id: String(i))) }
        #expect(activity.astraDiagnostics.count == 20)
        #expect(activity.astraDiagnostics.last?.id == "2")
        activity.clearDiagnostics()
        #expect(activity.astraDiagnostics.isEmpty)
    }

    @Test func astraNeverChecksAnUnverifiedPrivateStaleOrUnscoredDraft() async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        for mode in ["private", "missing", "stale", "low", "unscored", "long", "wrong", "empty", "cancelled"] {
            var released = false
            var reports: [DictationReviewStatus] = []
            var entries: [DictationReviewDiagnostic] = []
            review.begin(
                id: "id", original: sample,
                astra: { _ in
                    Issue.record("Unexpected Astra call for \(mode)")
                    return .init(edits: [])
                }, cancelAstra: { released = true }, tooLong: mode == "long",
                diagnostic: { entries.append($0) },
                report: { reports.append($0) }, didChange: { _, _ in })
            var event = scored(mode == "wrong" ? final : sample, score: mode == "low" ? 0.05 : 0.9)
            if mode == "unscored" { event.reviewRisk = nil }
            if mode == "empty" { event.reviewTranscript = nil }
            review.finished(event)
            let editor = DictationEditor.local(scene.input, start: 0) { _ in mode != "stale" }
            review.delivered(id: "id", editor: mode == "missing" ? nil : editor, concealed: mode == "private")
            if mode == "cancelled" { review.dismiss() }
            try await scene.wait { released }
            if mode == "private" { #expect(entries.isEmpty) }
            if mode == "cancelled" { #expect(entries.last?.status == .interrupted) }
            if mode == "low" { #expect(entries.last?.score == 0.05 && entries.last?.status == .lowRisk) }
            #expect(entries.allSatisfy { !$0.submitted && $0.returned == nil && $0.shown == 0 })
            if mode == "private" || mode == "cancelled" { #expect(reports.isEmpty) }
            if mode == "low" { #expect(reports == [.lowRisk]) }
            if mode == "unscored" { #expect(reports == [.unscored]) }
            if mode == "long" { #expect(reports == [.tooLong]) }
            #expect(scene.strip == nil)
            #expect(scene.input.insertions == 0)
        }
    }

    @Test(arguments: [true, false])
    func astraResponseCannotModifyEditedTextOrReopenADismissedReview(dismissed: Bool) async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        var resume: CheckedContinuation<Void, Never>?
        defer {
            resume?.resume()
            review.dismiss()
        }
        var statuses: [DictationReviewStatus] = []
        var entries: [DictationReviewDiagnostic] = []
        var released = false
        var returned = false
        review.begin(
            id: "id", original: sample,
            astra: { _ in
                await withCheckedContinuation { resume = $0 }
                returned = true
                return .init(edits: [.init(original: "飞叔", replacement: "飞书")])
            }, cancelAstra: { released = true }, submitted: { true }, diagnostic: { entries.append($0) },
            report: { statuses.append($0) }, didChange: { _, _ in })
        review.delivered(id: "id", editor: .local(scene.input, start: 0) { _ in true })
        review.finished(scored(sample))
        try await scene.wait { resume != nil }
        if dismissed { review.dismiss(newRecording: true) } else { scene.input.string = "changed" }
        resume?.resume()
        resume = nil
        try await scene.wait { released && returned }
        #expect(statuses == (dismissed ? [] : [.stale]))
        #expect(entries.map(\.status) == [.checking, dismissed ? .newRecording : .stale])
        #expect(entries.last?.submitted == true)
        #expect(entries.last?.returned == (dismissed ? nil : 1))
        #expect(entries.last?.shown == 0)
        #expect(scene.strip == nil)
        #expect(scene.input.string == (dismissed ? sample : "changed"))
        #expect(scene.input.insertions == 0)
    }

    @Test func astraFailuresAndEmptyResultsKeepTheOriginal() async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        let cases: [(DictationTranscript.AstraReview, DictationReviewStatus)] = [
            (.init(edits: []), .astraUnchanged), (.init(failure: .model), .astraFailed),
            (.init(failure: .timeout), .astraTimedOut), (.init(failure: .unavailable), .astraUnavailable),
            (.init(failure: .disconnected), .astraDisconnected), (.init(failure: .rateLimited), .astraRateLimited),
            (.init(failure: .rerouted), .astraRerouted), (.init(failure: .notSignedIn), .astraNotSignedIn),
            (.init(failure: .unsupported), .astraUnsupported), (.init(failure: .client), .astraClient),
            (.init(edits: [.init(original: "missing", replacement: "word")]), .astraInvalid),
        ]
        for (response, expected) in cases {
            var reports: [DictationReviewStatus] = []
            review.begin(
                id: "id", original: sample, astra: { _ in response },
                report: { reports.append($0) }, didChange: { _, _ in })
            review.delivered(id: "id", editor: .local(scene.input, start: 0) { _ in true })
            review.finished(scored(sample))
            try await scene.wait { !reports.isEmpty }
            #expect(reports == [expected])
            #expect(scene.strip == nil)
            #expect(scene.input.string == sample)
        }
    }

    @Test func noReviewResultOpensAnIslandToast() {
        let activity = ActivityOverlayModel(
            geometry: .init(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 500, topY: 900, screenWidth: 1000))
        for status: DictationReviewStatus in [.unchanged, .filtered, .offered, .failed] {
            activity.recordReview(status)
            #expect(activity.toast == nil)
            #expect(activity.lastDictationReview == status)
        }
        for status: DictationReviewStatus in [.checking, .astraTimedOut, .lowRisk, .astraUnchanged, .astraInvalid] {
            activity.recordReview(status, astra: true)
            #expect(activity.toast == nil)
            #expect(activity.lastDictationReview == .failed)
        }
    }

    @Test func onlyACompleteNonPrivateRawResultCanClaimThePaste() {
        let model = DictationModel()
        model.begin()
        model.finishing()
        var raw = DictationTranscript(text: sample, id: model.id)
        #expect(!model.canReview(raw, enabled: true, sensitive: false))
        raw.polishing = true
        #expect(!model.canReview(raw, enabled: false, sensitive: false))
        #expect(!model.canReview(raw, enabled: true, sensitive: true))
        #expect(model.takeTextForInsertion(raw) == nil)
        #expect(model.canReview(raw, enabled: true, sensitive: false))
        #expect(model.takeTextForInsertion(raw, reviewing: true) == sample)
        #expect(!model.owns(raw))
        #expect(model.takeTextForInsertion(.init(text: final, ended: true, id: model.id)) == nil)
        model.begin(.task)
        raw.id = model.id
        #expect(!model.canReview(raw, enabled: true, sensitive: false))
        model.begin()
        raw.id = model.id
        raw.unconfirmed = "…"
        #expect(!model.canReview(raw, enabled: true, sensitive: false))
    }

    @Test(arguments: [true, false])
    func realTextViewKeepsTheNameAndUndoesOneBatch(modelFirst: Bool) async throws {
        let scene = ReviewScene(text: sample)
        let history = OpenHootInputHistory()
        history.record(sample, id: "A")
        let review = DictationReviewController(
            surface: scene,
            copy: { _ in
                Issue.record("Unexpected copy")
                return false
            })
        defer { review.dismiss() }
        let editor = DictationEditor.local(scene.input, start: 0, active: { _ in true })
        var statuses: [DictationReviewStatus] = []
        review.begin(
            id: "A", original: sample, report: { statuses.append($0) },
            didChange: {
                history.revise(id: "A", from: $0, to: $1)
            })
        let polished = DictationTranscript(text: final, ended: true, id: "A")
        if modelFirst { review.finished(polished) } else { review.delivered(id: "A", editor: editor) }
        #expect(scene.strip == nil)
        review.finished(.init(text: "x", ended: true, id: "other"))
        if modelFirst { review.delivered(id: "A", editor: editor) } else { review.finished(polished) }
        try await scene.wait { scene.strip != nil }
        let strip = try #require(scene.strip)
        #expect(strip.frame.height == 32)
        #expect(strip.buttons.count == 4)
        #expect(scene.input.string == sample)
        #expect(scene.input.insertions == 0)
        try await scene.wait { scene.overlay?.words.count == 3 }
        if modelFirst { try scene.save("corrections") }
        let skips = strip.buttons.filter { $0.title == "×" }
        #expect(skips.count == 3)
        skips[1].performClick(nil)
        #expect(scene.input.string == sample)
        #expect(scene.input.insertions == 0)
        #expect(scene.strip?.buttons.first?.title == "替换")
        try await scene.wait { scene.overlay?.words.count == 2 }
        if modelFirst { try scene.save("excluded") }
        let apply = try #require(scene.strip?.buttons.first)
        apply.performClick(nil)
        apply.performClick(nil)
        try await scene.wait { scene.strip?.buttons.first?.title == "撤销" }
        #expect(scene.input.insertions == 1)
        #expect(scene.input.string == approved)
        #expect(scene.input.selectedRange().location == approved.utf16.count)
        #expect(history.items.map(\.text) == [approved])
        try await scene.wait { scene.overlay?.applied == true }
        if modelFirst { try scene.save("applied") }
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { scene.strip == nil }
        #expect(statuses == [.offered, .applied, .undone])
        #expect(scene.input.insertions == 2)
        #expect(scene.input.string == sample)
        #expect(history.items.map(\.text) == [sample])
    }

    @Test func missingGeometryMarksOnlyUnlocatedOriginalsAndLeavesApprovalAvailable() async throws {
        let draft = "用 Rain Cast 查一下 Click House 的安装文档。"
        for located in [0, 1] {
            let scene = ReviewScene(text: draft)
            let review = DictationReviewController(surface: scene, copy: { _ in false })
            defer { review.dismiss() }
            var diagnostic: DictationReviewDiagnostic?
            review.begin(
                id: "id", original: draft,
                astra: { _ in
                    .init(edits: [
                        .init(original: "Rain Cast", replacement: "Raycast"),
                        .init(original: "Click House", replacement: "ClickHouse"),
                    ])
                }, diagnostic: { diagnostic = $0 }, didChange: { _, _ in })
            var editor = DictationEditor.local(scene.input, start: 0) { _ in true }
            let measure = editor.highlightBounds
            editor.highlightBounds = { text, ranges in
                await measure(text, ranges.filter { $0.key < located })
            }
            review.delivered(id: "id", editor: editor)
            review.finished(scored(draft))
            try await scene.wait { diagnostic?.highlighted != nil }
            let strip = try #require(scene.strip)
            let entry = try #require(diagnostic)
            #expect(entry.highlighted == located && entry.shown == 2)
            #expect(!AstraReviewHistory.details(entry).contains("Rain Cast"))
            #expect(strip.originalMarks[0]?.isHidden == (located == 1))
            #expect(strip.originalMarks[1]?.isHidden == false)
            #expect(scene.input.selectedRange() == NSRange(location: draft.utf16.count, length: 0))
            #expect(scene.input.insertions == 0)
            try scene.save(located == 0 ? "fallback" : "partial")
            scene.approve?()
            try await scene.wait { scene.input.insertions == 1 }
            #expect(scene.input.string == "用 Raycast 查一下 ClickHouse 的安装文档。")
        }
    }

    @Test func tabApprovesOnlyTheCurrentSelectionAndTracksTheHoveredWord() async throws {
        let draft = "用 Rain Cast 查一下 Click House 的安装文档。"
        let scene = ReviewScene(text: draft)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        review.begin(
            id: "id", original: draft,
            astra: { _ in
                .init(edits: [
                    .init(original: "Rain Cast", replacement: "Raycast"),
                    .init(original: "Click House", replacement: "ClickHouse"),
                ])
            }, didChange: { _, _ in })
        review.delivered(id: "id", editor: .local(scene.input, start: 0) { _ in true })
        review.finished(scored(draft))
        try await scene.wait { scene.overlay?.words.count == 2 }
        let overlay = try #require(scene.overlay)
        #expect(overlay.hitTest(.zero) == nil)
        let originalApproval = try #require(scene.approve)
        let strip = try #require(scene.strip)
        #expect(strip.buttons.first?.accessibilityHelp()?.contains("Tab") == true)
        #expect(strip.originalMarks.values.allSatisfy { $0.isHidden })
        try scene.save("mixed")
        let skip = strip.buttons[2]
        let position = skip.convert(CGPoint(x: skip.bounds.midX, y: skip.bounds.midY), to: nil)
        let hover = try #require(
            NSEvent.mouseEvent(
                with: .mouseMoved, location: position, modifierFlags: [], timestamp: 0,
                windowNumber: scene.window.windowNumber, context: nil, eventNumber: 0, clickCount: 0, pressure: 0))
        strip.mouseMoved(with: hover)
        #expect(overlay.hovered == 1)
        try scene.save("hover")
        skip.performClick(nil)
        try await scene.wait { scene.overlay?.words.count == 1 }
        #expect(scene.overlay?.words[0] != nil && scene.overlay?.hovered == nil)
        originalApproval()
        await Task.yield()
        #expect(scene.input.string == draft)
        let currentApproval = try #require(scene.approve)
        currentApproval()
        currentApproval()
        #expect(scene.approve == nil)
        try await scene.wait { scene.overlay?.applied == true }
        #expect(scene.input.insertions == 1)
        #expect(scene.input.string == "用 Raycast 查一下 Click House 的安装文档。")
        #expect(scene.overlay?.words.count == 1 && scene.approve == nil)
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { scene.strip == nil }
        #expect(scene.input.string == draft && scene.overlay == nil)
    }

    @Test func obsoleteGeometryCannotPaintOverAnotherDraftAndTabCannotEditChangedText() async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        var resume: CheckedContinuation<Void, Never>?
        defer {
            resume?.resume()
            review.dismiss()
        }
        var completed = false
        var editor = DictationEditor.local(scene.input, start: 0) { _ in true }
        editor.highlightBounds = { _, _ in
            await withCheckedContinuation { resume = $0 }
            completed = true
            return [1: CGRect(x: 100, y: 50, width: 19, height: 14)]
        }
        review.begin(id: "a", original: sample) { _, _ in Issue.record("Stale write") }
        review.delivered(id: "a", editor: editor)
        review.finished(.init(text: final, ended: true, id: "a"))
        try await scene.wait { resume != nil }
        let obsolete = try #require(scene.approve)
        review.dismiss()
        review.begin(id: "b", original: sample) { _, _ in Issue.record("Stale write") }
        editor.highlightBounds = { _, _ in [:] }
        review.delivered(id: "b", editor: editor)
        review.finished(.init(text: final, ended: true, id: "b"))
        try await scene.wait { scene.approve != nil }
        obsolete()
        resume?.resume()
        resume = nil
        try await scene.wait { completed }
        #expect(scene.overlay == nil && scene.input.string == sample)
        scene.input.string = "Manual revision"
        scene.approve?()
        try await scene.wait { scene.strip == nil }
        #expect(scene.input.string == "Manual revision" && scene.input.insertions == 0)
        #expect(scene.approve == nil && scene.overlay == nil)
    }

    @Test func noWriteAfterFocusChangeManualRevisionOrReadOnly() async throws {
        let scene = ReviewScene(text: sample)
        let inactive = DictationEditor.local(scene.input, start: 0) { _ in false }
        #expect(await inactive.locate(sample, final) == nil)
        #expect(await inactive.replace(sample, final) == .stale)
        let editor = DictationEditor.local(scene.input, start: 0) { _ in true }
        scene.input.setSelectedRange(NSRange(location: 1, length: 2))
        #expect(await editor.replace(sample, final) == .stale)
        scene.input.setSelectedRange(NSRange(location: sample.utf16.count, length: 0))
        scene.input.isEditable = false
        #expect(await editor.replace(sample, final) == .stale)
        scene.input.isEditable = true
        scene.input.string = sample.replacingOccurrences(of: "发给", with: "寄给")
        scene.input.setSelectedRange(NSRange(location: sample.utf16.count, length: 0))
        #expect(await editor.replace(sample, final) == .stale)
        #expect(scene.input.insertions == 0)
    }

    @Test func copiedOnlyAfterTheExplicitCopyButtonAndNeverInserted() async throws {
        let scene = ReviewScene(text: sample)
        var copies: [String] = []
        let review = DictationReviewController(
            surface: scene,
            copy: {
                copies.append($0)
                return true
            })
        defer { review.dismiss() }
        let editor = DictationEditor(
            locate: { _, _ in .init(anchor: nil, canReplace: false) },
            replace: { _, _ in
                Issue.record("A copy-only destination was edited")
                return .stale
            })
        review.begin(id: "A", original: sample) { _, _ in Issue.record("Copy changed history") }
        review.finished(.init(text: final, ended: true, id: "A"))
        review.delivered(id: "A", editor: editor)
        try await scene.wait { scene.strip != nil }
        #expect(scene.strip?.buttons.first?.title == "复制修改稿")
        #expect(scene.approve == nil)
        #expect(copies.isEmpty)
        try scene.save("copy")
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { !copies.isEmpty }
        #expect(copies == [String(final.dropLast()) + "。"])
        #expect(scene.input.string == sample)
    }

    @Test(arguments: [true, false])
    func negativeResultsWaitForDeliveryAndExplainWhyNothingAppeared(modelFirst: Bool) async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        var statuses: [DictationReviewStatus] = []
        let editor = DictationEditor.local(scene.input, start: 0, active: { _ in false })
        for status in [DictationReviewStatus.unchanged, .filtered, .failed, .noEditor, .stale] {
            statuses.removeAll()
            let id = status.rawValue
            review.begin(
                id: id, original: sample, report: { statuses.append($0) },
                didChange: { _, _ in
                    Issue.record("Unexpected history write")
                })
            var value = DictationTranscript(text: sample, ended: true, id: id)
            if status == .filtered { value.text = sample + "!" }
            if status == .failed { value.polishFailed = true }
            if status == .stale { value.text = final }
            if modelFirst { review.finished(value) }
            #expect(statuses.isEmpty)
            review.delivered(id: id, editor: status == .noEditor ? nil : editor)
            if !modelFirst { review.finished(value) }
            try await scene.wait { !statuses.isEmpty }
            review.finished(.init(text: final, ended: true, id: id))
            #expect(statuses == [status])
            #expect(scene.strip == nil)
        }
        #expect(scene.input.insertions == 0)
    }

    @Test func aPrivateDestinationOrCancelledDeliveryDoesNotReportEvenAnUnchangedResult() async {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        let editor = DictationEditor.local(scene.input, start: 0, active: { _ in true })
        for value in [sample, final] {
            review.begin(
                id: "private", original: sample, report: { _ in Issue.record("Private result") }, didChange: { _, _ in }
            )
            review.finished(.init(text: value, ended: true, id: "private"))
            review.delivered(id: "private", editor: nil, concealed: true)
            review.delivered(id: "private", editor: editor)
        }
        review.begin(
            id: "cancelled", original: sample, report: { _ in Issue.record("Stale result") }, didChange: { _, _ in })
        review.finished(.init(text: final, ended: true, id: "cancelled"))
        review.dismiss()
        review.delivered(id: "cancelled", editor: editor)
        await Task.yield()
        #expect(scene.strip == nil)
    }

    @Test func missingPrivateFailedAndLateResultsLeaveNoStrip() async {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        let editor = DictationEditor.local(scene.input, start: 0, active: { _ in true })
        for i in 0..<5 {
            let id = String(i)
            review.begin(id: id, original: sample) { _, _ in Issue.record("Unexpected history write") }
            var value = DictationTranscript(text: final, ended: true, id: id)
            if i == 0 { value.failed = true }
            if i == 1 { value.polishFailed = true }
            if i == 2 { value.text = sample }
            review.finished(value)
            review.delivered(id: id, editor: i == 3 ? nil : editor)
            if i == 4 { review.dismiss() }
            await Task.yield()
            #expect(scene.strip == nil)
        }
    }

    @Test func shrinkingACopyOnlyBatchRechecksTheRemainingSpan() async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(
            surface: scene,
            copy: { _ in
                Issue.record("Unexpected copy")
                return false
            })
        defer { review.dismiss() }
        let editor = DictationEditor(
            locate: { _, text in .init(anchor: nil, canReplace: !text.contains("飞书")) },
            replace: { _, _ in
                Issue.record("Excluding a word must not edit the field")
                return .stale
            })
        review.begin(id: "A", original: sample) { _, _ in Issue.record("Unexpected history write") }
        review.delivered(id: "A", editor: editor)
        review.finished(.init(text: final, ended: true, id: "A"))
        try await scene.wait { scene.strip?.buttons.first?.title == "复制修改稿" }
        scene.strip?.buttons.last?.performClick(nil)
        try await scene.wait { scene.strip?.buttons.first?.title == "替换" }
        #expect(scene.input.string == sample)
    }

    @Test func frameAvoidsTheEditorAtScreenEdgesAndWindowNeverBecomesKey() {
        let window = DictationReviewPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        #expect(!window.canBecomeKey && !window.canBecomeMain)
        for x in [-1440, 0, 1440] {
            let area = CGRect(x: x, y: -240, width: 1440, height: 850)
            for y in [area.minY + 15, area.midY, area.maxY - 31] {
                let anchor = CGRect(x: area.maxX - 150, y: y, width: 120, height: 30)
                let frame = DictationReviewWindow.frame(
                    size: CGSize(width: 510, height: DictationCorrectionStrip.height), anchor: anchor, in: area)
                #expect(area.contains(frame))
                #expect(!frame.intersects(anchor))
            }
        }
    }

    @Test func twoNamesCanBeApprovedTogetherAndUndoneInOneEdit() async throws {
        let draft = "我觉得 Celia Murphy 和 Sofia Rona 的演技都特别好。"
        let revised = "我觉得 Cillian Murphy 和 Saoirse Ronan 的演技都特别好。"
        let scene = ReviewScene(text: draft)
        let review = DictationReviewController(
            surface: scene,
            copy: { _ in
                Issue.record("An ordinary long edit must not require a clipboard copy")
                return false
            })
        defer { review.dismiss() }
        let local = DictationEditor.local(scene.input, start: 0) { _ in true }
        let editor = DictationEditor(
            locate: { before, after in
                guard let edit = DictationEditor.Edit(start: 0, before: before, after: after) else { return nil }
                return .init(
                    anchor: nil, canReplace: edit.canType, targetPID: ProcessInfo.processInfo.processIdentifier)
            },
            replace: { before, after in
                guard let edit = DictationEditor.Edit(start: 0, before: before, after: after), edit.canType
                else { return .unsupported }
                scene.input.insertText(edit.replacement, replacementRange: edit.range)
                scene.input.setSelectedRange(NSRange(location: edit.revisedEnd, length: 0))
                return .changed
            }, confirmsDraft: local.confirmsDraft, highlightBounds: local.highlightBounds)
        review.begin(
            id: "id", original: draft,
            astra: { _ in
                .init(edits: [
                    .init(original: "Celia Murphy", replacement: "Cillian Murphy"),
                    .init(original: "Sofia Rona", replacement: "Saoirse Ronan"),
                ])
            }, didChange: { _, _ in })
        review.delivered(id: "id", editor: editor)
        review.finished(scored(draft))
        try await scene.wait { scene.overlay?.words.count == 2 }
        let button = try #require(scene.strip?.buttons.first)
        #expect(button.title == "替换")
        #expect(button.accessibilityHelp()?.contains("Tab") == true)
        try scene.save("two-names")
        let approve = try #require(scene.approve)
        approve()
        try await scene.wait { scene.overlay?.applied == true }
        #expect(scene.input.string == revised && scene.input.insertions == 1)
        try scene.save("two-names-applied")
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { scene.strip == nil }
        #expect(scene.input.string == draft && scene.input.insertions == 2)
    }

    @Test func webEditsUseOneContiguousRangeAndNoControlKeys() throws {
        let old = "👩🏽‍💻 ab 📎"
        let new = "👩🏽‍💻 abc 📎"
        for (source, target) in [(old, new), (new, old), (sample, approved), (approved, sample), ("A", "B")] {
            let edit = try #require(DictationEditor.Edit(start: 2, before: source, after: target))
            let document = "⚽️" + source + " untouched"
            let applied = (document as NSString).replacingCharacters(in: edit.range, with: edit.replacement)
            #expect(applied == "⚽️" + target + " untouched")
            #expect(edit.originalEnd == 2 + source.utf16.count)
            #expect(edit.revisedEnd == 2 + target.utf16.count)
            #expect(edit.canType)
        }
        #expect(DictationEditor.Edit(start: -1, before: old, after: new) == nil)
        #expect(DictationEditor.Edit(start: Int.max, before: old, after: new) == nil)
        #expect(DictationEditor.Edit(start: 0, before: old, after: old) == nil)
        for length in [20, 21, 29, 256] {
            let long = String(repeating: "m", count: length)
            for (before, after) in [("z", long), (long, "z")] {
                let edit = try #require(DictationEditor.Edit(start: 0, before: before, after: after))
                #expect(edit.canType)
                #expect(edit.range.length == before.utf16.count && edit.replacement == after)
            }
        }
        for value in ["a\rb", "x\ny", "x\ty", "A\u{2028}B", String(repeating: "m", count: 29) + "\n"] {
            let edit = try #require(DictationEditor.Edit(start: 0, before: "z", after: value))
            #expect(!edit.canType)
        }
    }

    @Test func aStaleCopyTargetAndAnUncertainEditNeverWriteOrRetry() async throws {
        for copyOnly in [true, false] {
            let scene = ReviewScene(text: sample)
            var writes = 0
            var probes = 0
            let review = DictationReviewController(
                surface: scene,
                copy: { _ in
                    Issue.record("No clipboard write after the focus changed")
                    return false
                })
            defer { review.dismiss() }
            let editor = DictationEditor(
                locate: { _, _ in
                    probes += 1
                    return probes == 1 ? .init(anchor: nil, canReplace: !copyOnly) : nil
                },
                replace: { _, _ in
                    writes += 1
                    return .uncertain
                })
            review.begin(id: "A", original: sample) { _, _ in Issue.record("Unverified history update") }
            review.delivered(id: "A", editor: editor)
            review.finished(.init(text: final, ended: true, id: "A"))
            try await scene.wait { scene.strip != nil }
            let button = try #require(scene.strip?.buttons.first)
            button.performClick(nil)
            button.performClick(nil)
            try await scene.wait { scene.strip?.buttons.first == nil }
            #expect(writes == (copyOnly ? 0 : 1))
            #expect(probes == (copyOnly ? 2 : 1))
        }
    }

    @Test func keepingEveryWordDismissesWithoutChangingTheEditor() async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        review.begin(id: "A", original: sample) { _, _ in Issue.record("Unexpected history write") }
        review.delivered(id: "A", editor: .local(scene.input, start: 0) { _ in true })
        review.finished(.init(text: final, ended: true, id: "A"))
        try await scene.wait { scene.strip != nil }
        for _ in 0..<3 { scene.strip?.buttons.last?.performClick(nil) }
        #expect(scene.strip == nil)
        #expect(scene.input.string == sample)
        #expect(scene.input.insertions == 0)
    }

    @Test func historyNeverRecreatesAnExpiredItemOrEditsTheWrongDelivery() {
        let now = Date()
        let history = OpenHootInputHistory()
        history.record(sample, id: "one", at: now)
        history.revise(id: "two", from: sample, to: approved)
        history.revise(id: "one", from: approved, to: final)
        #expect(history.items.map(\.text) == [sample])
        history.revise(id: "one", from: sample, to: approved)
        #expect(history.items.map(\.at) == [now.timeIntervalSince1970 * 1000])
        history.expire(at: now.addingTimeInterval(OpenHootInputHistory.keptFor + 1))
        history.revise(id: "one", from: approved, to: sample)
        #expect(history.items.isEmpty)
    }

    @Test func singleSuggestionOnlyShowsTheChangedTerm() throws {
        let input = "明天把这份需球文档发到飞书群里。"
        let scene = ReviewScene(text: input)
        let review = try #require(DictationCorrections(original: input, polished: "明天把这份需求文档发到飞书群里。"))
        scene.show(.review(review, copy: false), at: nil, clicked: { _ in }, dismissed: {})
        #expect(scene.strip?.buttons.count == 2)
        #expect(scene.strip?.buttons.first?.title == "替换")
        try scene.save("single")
    }

    @Test func overflowKeepsApprovalVisibleAndSupportsEnglish() throws {
        let scene = ReviewScene(text: sample)
        let batch = try #require(DictationCorrections(original: sample, polished: final))
        for width in [300, 420, 760] {
            let strip = DictationCorrectionStrip(
                .review(batch, copy: false), maxWidth: CGFloat(width), language: .english
            ) { _ in }
            #expect(strip.frame.width <= CGFloat(width))
            let action = try #require(strip.buttons.first)
            #expect(strip.bounds.contains(action.frame))
            #expect(action.title == "Replace")
            if width < 400 {
                let scroll = try #require(strip.scroll)
                let arrows = strip.subviews.compactMap { $0 as? NSButton }
                let next = try #require(arrows.first { $0.title == "›" })
                let previous = try #require(arrows.first { $0.title == "‹" })
                let frame = action.frame
                next.performClick(nil)
                #expect(scroll.documentVisibleRect.minX > 0)
                #expect(action.frame == frame)
                previous.performClick(nil)
                #expect(scroll.documentVisibleRect.minX == 0)
            }
        }
        scene.language = .english
        scene.show(.review(batch, copy: false), at: nil, clicked: { _ in }, dismissed: {})
        try scene.save("english")
    }
}

@MainActor
private final class PreviewPause {
    private var continuation: CheckedContinuation<Void, Never>?
    var permitted = true
    var focused = true
    var waiting: Bool { continuation != nil }
    private(set) var finished = false
    func wait() async {
        await withCheckedContinuation { continuation = $0 }
        finished = true
    }
    func resume() {
        continuation?.resume()
        continuation = nil
    }
}

private final class ReviewInput: NSTextView {
    var insertions = 0
    override func insertText(_ string: Any, replacementRange: NSRange) {
        insertions += 1
        super.insertText(string, replacementRange: replacementRange)
    }
}

/// The same AppKit strip and a real NSTextView share a single offscreen canvas for evidence.
@MainActor
private final class ReviewScene: DictationReviewSurface {
    let window: NSWindow
    let canvas: NSView
    let input: ReviewInput
    var strip: DictationCorrectionStrip?
    var overlay: DictationWordHighlights?
    var approve: (() -> Void)?
    var onInput: (@MainActor () -> Void)?
    var canMonitor = true
    var language = AppLanguage.chinese
    init(text: String) {
        let bounds = NSRect(x: 0, y: 0, width: 664, height: 172)
        window = NSWindow(contentRect: bounds, styleMask: .borderless, backing: .buffered, defer: false)
        canvas = ReviewBackground(frame: bounds)
        window.contentView = canvas
        input = ReviewInput(frame: NSRect(x: 44, y: 42, width: 578, height: 39))
        input.drawsBackground = false
        input.font = .systemFont(ofSize: 18)
        input.textColor = .init(white: 0.12, alpha: 1)
        input.string = text
        input.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
        canvas.addSubview(input)
    }

    func observeInput(dismissed: @escaping @MainActor () -> Void) -> Bool {
        guard canMonitor else { return false }
        onInput = dismissed
        return true
    }

    func show(
        _ content: DictationCorrectionStrip.Content, at anchor: CGRect?, targetPID: pid_t? = nil,
        clicked: @escaping (DictationCorrectionStrip.Action) -> Void, dismissed: @escaping @MainActor () -> Void
    ) {
        disarm()
        strip?.removeFromSuperview()
        if case .review(_, copy: false) = content, targetPID != nil {
            approve = { clicked(.approve) }
        }
        let view = DictationCorrectionStrip(
            content, maxWidth: 612, language: language, tabEnabled: approve != nil,
            hovered: { [weak self] id in self?.overlay?.hovered = id }, clicked: clicked)
        view.frame = DictationReviewWindow.frame(
            size: view.frame.size, anchor: CGRect(x: 42, y: 24, width: 560, height: 77), in: canvas.bounds)
        canvas.addSubview(view)
        strip = view
        canvas.layoutSubtreeIfNeeded()
    }
    func highlight(_ frames: [Int: CGRect], applied: Bool) -> Int {
        overlay?.removeFromSuperview()
        overlay = nil
        if !applied { strip?.markUnlocatedWords(except: Set(frames.keys)) }
        guard !frames.isEmpty else { return 0 }
        let rects = frames.mapValues { canvas.convert(window.convertFromScreen($0), from: nil) }
        let overlay = DictationWordHighlights(frame: canvas.bounds, words: rects, applied: applied)
        canvas.addSubview(overlay)
        self.overlay = overlay
        return frames.count
    }
    func disarm() {
        approve = nil
        overlay?.removeFromSuperview()
        overlay = nil
    }
    func hide() {
        onInput = nil
        disarm()
        strip?.removeFromSuperview()
        strip = nil
    }
    func wait(_ ready: () -> Bool) async throws {
        // A cold AppKit run can keep the main actor busy across several tests.
        // Give queued review callbacks bounded turns once the actor resumes.
        for _ in 0..<200 {
            if ready() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        try #require(ready())
    }
    func save(_ name: String) throws {
        if ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil {
            try renderPreview("strip-" + name, in: canvas)
        }
    }
}

private final class ReviewBackground: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(srgbRed: 0.946, green: 0.951, blue: 0.965, alpha: 1).setFill()
        bounds.fill()
        let box = NSBezierPath(roundedRect: NSRect(x: 25, y: 24, width: 614, height: 77), xRadius: 13, yRadius: 13)
        NSColor.white.setFill()
        box.fill()
        NSColor(srgbRed: 0.33, green: 0.56, blue: 0.98, alpha: 0.65).setStroke()
        box.stroke()
    }
}
