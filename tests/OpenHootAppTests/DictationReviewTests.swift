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
    private let sampleEdits: [DictationTranscript.AstraReview.Edit] = [
        .init(original: "原形", replacement: "原型"),
        .init(original: "小舟", replacement: "小周"),
        .init(original: "飞叔", replacement: "飞书"),
    ]

    @Test func defaultsStillRequireAnEligibleCaptureAndRespectOptOut() throws {
        let name = "OpenHoot.DictationReviewTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "openhoot.reviewDictationWords")
        AppPreferences.applyProofreadingDefaults(in: defaults)
        func permits(_ privacy: FieldPrivacy, stereo: Bool = false, supported: Bool = true) -> Bool {
            AppPreferences.mayReviewWithAstra(
                sensitive: privacy == .sensitive, systemAudio: stereo, supported: supported,
                defaults: defaults)
        }
        #expect(permits(.standard))
        #expect(AppPreferences.autoReplaceAstra(in: defaults))
        defaults.set(false, forKey: AppPreferences.autoReplaceAstraKey)
        #expect(!AppPreferences.autoReplaceAstra(in: defaults) && permits(.standard))
        defaults.set(true, forKey: AppPreferences.autoReplaceAstraKey)
        #expect(permits(.unknown))
        #expect(!permits(.unknown, stereo: true))
        #expect(!permits(.unknown, supported: false))
        #expect(!permits(.sensitive))
        #expect(!permits(.standard, stereo: true))
        #expect(!permits(.standard, supported: false))
        defaults.set(false, forKey: AppPreferences.astraDictationReviewKey)
        #expect(!permits(.standard))
        #expect(!permits(.unknown))
        #expect(!AppPreferences.autoReplaceAstra(in: defaults))
    }

    private func scored(_ text: String, id: String) -> DictationTranscript {
        var value = DictationTranscript(text: text, ended: true, id: id)
        value.reviewRisk = .init(score: 0.9, suspects: [])
        value.reviewTranscript = text
        return value
    }

    @Test(arguments: ["edit", "empty", "revoke", "interrupt"])
    func ownDraftReviewUsesNoSelectionBeforeThereIsACorrection(_ scenario: String) async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: {})
        defer { review.dismiss() }
        var editor = scene.editor
        editor.usesKeyboardVerification = true
        editor.reviewOwnDraft = { scenario != "revoke" }
        editor.confirmsDraft = { _ in
            Issue.record("Unexpected readback before model request")
            return false
        }
        var statuses = [DictationReviewStatus]()
        var calls = 0
        review.begin(
            id: "id", original: sample, editor: editor,
            astra: {
                calls += 1
                #expect(statuses == [.checking] && scene.input.insertions == 0 && scene.strip == nil)
                if scenario == "interrupt" { scene.onInput?() }
                return .init(edits: scenario == "empty" ? [] : sampleEdits)
            }, autoReplace: { true }, status: { statuses.append($0) }, didChange: { _, _ in })
        let expected: DictationReviewStatus =
            switch scenario {
            case "edit": .applied
            case "empty": .astraUnchanged
            case "revoke": .stale
            default: .interrupted
            }
        try await scene.wait { statuses.last == expected }
        #expect(calls == (scenario == "revoke" ? 0 : 1))
        #expect(scene.input.string == (scenario == "edit" ? "我先把交互原型发给小周，确认后再同步到飞书群里。" : sample))
        #expect(scene.input.insertions == (scenario == "edit" ? 1 : 0))
    }

    @Test(arguments: [true, false], [true, false])
    func unchangedKeyboardDraftRequiresReadbackBeforeLearning(whole: Bool, delivered: Bool) async throws {
        let scene = ReviewScene(text: delivered ? sample : "")
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        var editor = scene.editor
        editor.usesKeyboardVerification = true
        editor.reviewOwnDraft = { true }
        var statuses = [DictationReviewStatus]()
        var kept = [String]()
        review.begin(
            id: "keyboard", original: sample, editor: editor,
            astra: { whole ? .init(polishedText: sample) : .init(edits: []) },
            status: { statuses.append($0) }, didKeep: { text, _ in kept.append(text) },
            didChange: { _, _ in Issue.record("Unexpected edit") })
        try await scene.wait { scene.onInput == nil }
        #expect(statuses == [.checking, .astraUnchanged])
        #expect(kept == (delivered ? [sample] : []))
        #expect(scene.input.insertions == 0 && scene.strip == nil)
    }

    @Test func keyboardVerificationStartsAutomaticallyAndOnlyUndoNeedsAClick() async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: {})
        defer { review.dismiss() }
        var editor = scene.editor
        let verify = editor.confirmsDraft
        var checks = 0
        var requests = 0
        var statuses = [DictationReviewStatus]()
        editor.usesKeyboardVerification = true
        editor.confirmsDraft = { text in
            checks += 1
            #expect(scene.onInput != nil && scene.strip == nil && statuses.isEmpty)
            return await verify(text)
        }
        review.begin(
            id: "id", original: sample, editor: editor,
            astra: {
                requests += 1
                #expect(checks == 1 && statuses == [.checking])
                return .init(edits: sampleEdits)
            }, autoReplace: { true }, status: { statuses.append($0) }, didChange: { _, _ in })
        #expect(scene.strip == nil && scene.onInput != nil && scene.approve == nil)
        try await scene.wait { statuses.last == .applied }
        #expect(statuses == [.checking, .previewing, .applied])
        #expect(requests == 1 && checks == 1 && scene.input.insertions == 1)
        let undo = try #require(scene.strip?.buttons.first)
        #expect(undo.title == "撤销" && scene.strip?.buttons.count == 1)
        undo.performClick(nil)
        try await scene.wait { statuses.last == .undone }
        #expect(scene.input.string == sample && scene.onInput == nil)
    }

    @Test(arguments: ["typing", "during-readback", "monitor", "stale", "new-recording"])
    func keyboardReviewCancelsBeforeSendingAnUnverifiedDraft(_ reason: String) async throws {
        let scene = ReviewScene(text: sample)
        scene.canMonitor = reason != "monitor"
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        var checks = 0
        var statuses = [DictationReviewStatus]()
        var editor = scene.editor
        editor.usesKeyboardVerification = true
        editor.confirmsDraft = { _ in
            checks += 1
            if reason == "during-readback" {
                scene.onInput?()
                return true
            }
            return false
        }
        review.begin(
            id: "id", original: sample, editor: editor,
            astra: {
                Issue.record("Unexpected remote review")
                return .init(edits: [])
            }, autoReplace: { true }, status: { statuses.append($0) },
            didChange: { _, _ in Issue.record("Unexpected edit") })
        #expect(scene.strip == nil)
        switch reason {
        case "typing": scene.onInput?()
        case "new-recording": review.dismiss(newRecording: true)
        default: break
        }
        try await scene.wait { !statuses.isEmpty }
        await Task.yield()
        let expected: DictationReviewStatus =
            reason == "stale" ? .stale : (reason == "new-recording" ? .newRecording : .interrupted)
        #expect(statuses == [expected])
        #expect(checks == (reason == "stale" || reason == "during-readback" ? 1 : 0))
        #expect(scene.input.insertions == 0 && scene.onInput == nil && scene.strip == nil)
    }

    @Test func wholeRevisionShowsWordPairsOnTheRevisedTextWithoutDelayingTheWrite() async throws {
        let original = "嗯，把雷卡和 OpenHud 的进展发给我，呃，今天发。"
        let revised = "今天把 Raycast 和 OpenHoot 的进展发给我。"
        let scene = ReviewScene(text: original)
        let controller = DictationReviewController(
            surface: scene, copy: { _ in false }, previewPause: { Issue.record("Unexpected preview delay") })
        defer { controller.dismiss() }
        var statuses: [DictationReviewStatus] = []
        controller.begin(
            id: "revision", original: original, editor: scene.editor,
            astra: {
                .init(polishedText: revised)
            }, autoReplace: { true }, status: { statuses.append($0) },
            didKeep: { text, words in
                #expect(text == revised)
                #expect(words == ["Raycast", "OpenHoot"])
            }, didChange: { _, _ in })
        try await scene.wait { scene.overlay?.applied == true }
        let strip = try #require(scene.strip)
        #expect(statuses == [.checking, .applied])
        #expect(scene.input.string == revised && scene.input.insertions == 1)
        #expect(scene.overlay?.words.count == 2)
        #expect(strip.buttons.map(\.title) == ["撤销"])
        try scene.save("revision-terms")
        strip.buttons.first?.performClick(nil)
        try await scene.wait { statuses.last == .undone }
        #expect(scene.input.string == original && scene.input.insertions == 2)
        #expect(scene.overlay == nil && scene.strip == nil)
    }

    @Test(arguments: [true, false])
    func polishWithoutAWordCorrectionFinishesWithoutShowingAStrip(_ confirmed: Bool) async throws {
        let original = "嗯，现在热词提取这个环节的整体耗时是多少"
        let revised = "现在热词提取这个环节的整体耗时是多少？"
        let scene = ReviewScene(text: original)
        let local = scene.editor
        let editor = DictationEditor(
            locate: local.locate,
            replace: { before, after in
                guard await local.replace(before, after) == .changed else { return .stale }
                return confirmed ? .changed : .pasteSent
            }, confirmsDraft: local.confirmsDraft, usesKeyboardVerification: !confirmed, reviewOwnDraft: { true })
        let controller = DictationReviewController(
            surface: scene, copy: { _ in false }, previewPause: { Issue.record("Unexpected word preview") })
        defer { controller.dismiss() }
        var statuses = [DictationReviewStatus]()
        var kept = [String]()
        var changes = [String]()
        var closed = false
        controller.begin(
            id: "polish", original: original, editor: editor, astra: { .init(polishedText: revised) },
            cancelAstra: { closed = true }, autoReplace: { true }, status: { statuses.append($0) },
            didKeep: { text, words in
                #expect(words.isEmpty)
                kept.append(text)
            },
            didChange: { before, after in
                #expect(before == original)
                changes.append(after)
            })
        try await scene.wait { statuses.count == 2 }
        #expect(statuses == [.checking, confirmed ? .applied : .uncertain])
        #expect(scene.input.string == revised && scene.input.insertions == 1)
        #expect(changes == (confirmed ? [revised] : []) && kept == changes)
        #expect(scene.strip == nil && scene.highlighted == nil)
        #expect(closed && scene.onInput == nil)
        if confirmed { try scene.save("revision-silent") }
    }

    @Test func wholeDraftReviewReplacesOnlyTheDeliveredRangeAndUndoesOnce() async throws {
        let model = DictationModel()
        model.begin()
        model.finishing(reviewing: true)
        let raw = "嗯，那个，周三，不对，周四发给 OpenHud 的设计组。然后，那个，报价页先别删，放最后。"
        let final = "1. 周四发给 OpenHoot 的设计组。\n2. 报价页保留，移到最后。"
        let transcript = DictationTranscript(text: raw, ended: true, id: model.id)
        let before = "已有草稿："
        let scene = ReviewScene(text: before)
        let editor = DictationEditor.local(scene.input, start: before.utf16.count) { _ in true }
        let response = PreviewPause()
        var requests = 0
        let first = try #require(model.takeTextForInsertion(transcript))
        scene.input.insertText(first, replacementRange: scene.input.selectedRange())
        #expect(model.takeTextForInsertion(transcript) == nil)
        model.waitForReview(id: model.id)
        let controller = DictationReviewController(
            surface: scene, copy: { _ in false }, previewPause: { Issue.record("Unexpected word preview") })
        defer {
            controller.dismiss()
            response.resume()
        }
        var statuses = [DictationReviewStatus]()
        var kept = [String]()
        var undone = false
        let history = OpenHootInputHistory()
        history.record(first, id: model.id)
        controller.begin(
            id: model.id, original: first, editor: editor,
            astra: {
                requests += 1
                #expect(scene.input.string == before + raw)
                await response.wait()
                return .init(polishedText: final)
            }, autoReplace: { true },
            status: {
                statuses.append($0)
                model.reviewStatus($0, id: model.id)
            },
            didKeep: { text, _ in kept.append(text) }, didUndo: { undone = true },
            didChange: { from, to in
                #expect(history.revise(id: model.id, from: from, to: to))
            })
        try await scene.wait { response.waiting }
        #expect(model.caption?.text(in: .english) == "Checking")
        #expect(scene.input.string == before + raw && scene.strip == nil && kept.isEmpty)
        response.resume()
        try await scene.wait { statuses.last == .applied }
        #expect(!model.visible && requests == 1 && scene.input.insertions == 2)
        #expect(scene.input.string == before + final && history.items.map(\.text) == [final])
        #expect(kept == [final])
        let undo = try #require(scene.strip?.buttons.first)
        undo.performClick(nil)
        try await scene.wait { statuses.last == .undone }
        #expect(scene.input.string == before + raw && history.items.map(\.text) == [raw])
        #expect(undone && statuses == [.checking, .applied, .undone])
    }

    @Test(arguments: ["edit", "send", "next", "unchanged", "empty", "failure", "revoke"])
    func aLatePolishCanNeverOverwriteNewInputOrEraseTheDraft(_ scenario: String) async throws {
        let scene = ReviewScene(text: sample)
        let response = PreviewPause()
        let controller = DictationReviewController(surface: scene, copy: { _ in false })
        defer {
            controller.dismiss()
            response.resume()
        }
        var statuses = [DictationReviewStatus]()
        var kept = [String]()
        controller.begin(
            id: "A", original: sample, editor: scene.editor,
            astra: {
                await response.wait()
                switch scenario {
                case "empty": return .init(polishedText: "  \n")
                case "failure": return .init(failure: .model)
                case "unchanged": return .init(polishedText: sample)
                default: return .init(polishedText: final)
                }
            }, autoReplace: { response.permitted }, status: { statuses.append($0) },
            didKeep: { text, _ in kept.append(text) }, didChange: { _, _ in Issue.record("Unexpected revision") })
        try await scene.wait { response.waiting }
        switch scenario {
        case "edit": scene.input.string = "Edited"
        case "send":
            scene.input.string = ""
            scene.onInput?()
        case "next": controller.dismiss(newRecording: true)
        case "revoke": response.permitted = false
        default: break
        }
        let expected = scene.input.string
        response.resume()
        try await scene.wait { response.finished && statuses.count >= 2 }
        #expect(scene.input.string == expected && scene.input.insertions == 0)
        #expect(scene.strip == nil && kept == (scenario == "unchanged" ? [sample] : []))
    }

    @Test(arguments: [true, false])
    func wholeRevisionNeverAutoAppliesWhenOnlyManualOrCopyIsAvailable(_ copyOnly: Bool) async throws {
        let scene = ReviewScene(text: sample)
        var copied: String?
        let review = DictationReviewController(
            surface: scene,
            copy: {
                copied = $0
                return true
            })
        defer { review.dismiss() }
        let editor = DictationEditor(
            locate: { _, _ in .init(anchor: nil, canReplace: !copyOnly) },
            replace: { before, after in
                #expect(!copyOnly && before == sample)
                scene.input.string = after
                return .changed
            }, confirmsDraft: { _ in true })
        let revised = "第一段。\n\n第二段。"
        var statuses = [DictationReviewStatus]()
        review.begin(
            id: "A", original: sample, editor: editor, astra: { .init(polishedText: revised) },
            autoReplace: { copyOnly }, status: { statuses.append($0) }, didChange: { _, _ in })
        try await scene.wait { scene.strip != nil }
        #expect(statuses == [.checking, copyOnly ? .copyOnly : .offered])
        #expect(scene.input.string == sample && copied == nil && scene.highlighted == nil)
        let button = try #require(scene.strip?.buttons.first)
        button.performClick(nil)
        try await scene.wait { copied != nil || statuses.last == .applied }
        #expect(copied == (copyOnly ? revised : nil))
        #expect(scene.input.string == (copyOnly ? sample : revised))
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
            id: "id", original: draft, editor: scene.editor,
            astra: {
                #expect(scene.onInput != nil)
                return .init(edits: [
                    .init(original: "Celia Murphy", replacement: "Cillian Murphy"),
                    .init(original: "Sofia Rona", replacement: "Saoirse Ronan"),
                ])
            }, autoReplace: { true }, status: { statuses.append($0) },
            didChange: { history.revise(id: "id", from: $0, to: $1) })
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
        #expect(statuses == [.checking, .previewing, .applied, .undone])
        #expect(scene.onInput == nil)
    }

    private func recordedContext(_ terms: [String], trace: ContextTrace? = nil) async -> TemporaryDictionary {
        let context = TemporaryDictionary(
            enabled: { true }, trace: trace, extract: { _ in terms },
            read: { .init(lines: terms, frontmost: { true }, isCurrent: { true }) })
        await context.work?.value
        context.recordingStarted()
        await context.extraction?.value
        context.seal()
        await context.verification?.value
        return context
    }

    @Test(arguments: ["unchanged", "failed", "filtered", "cancelled", "noContext", "unmarked", "disabled"])
    func learnsOnlyConfirmedVisibleNamesInAnUnchangedDraft(_ outcome: String) async throws {
        let draft = "请向青岚演示 Mera、Pip 和 KiteDeck。"
        let scene = ReviewScene(text: draft)
        let controller = DictationReviewController(surface: scene, copy: { _ in false })
        defer { controller.dismiss() }
        let dictionary = ProofreadingDictionary()
        let names = ["青岚", "Mera", "Kite", "KiteDeck", "OtherProject"]
        let snapshot = outcome == "noContext" ? nil : await recordedContext(names)
        var calls = [String]()
        var finished = false
        var released = false
        let learning = DictionaryLearning(
            enabled: { outcome != "disabled" },
            classify: { text, hints, corrections in
                calls.append("classify")
                #expect(text == draft && dictionary.entries.isEmpty)
                // Pip has no screen evidence. Kite is only part of a longer word.
                #expect(hints == ["青岚", "Mera", "KiteDeck"] && corrections.isEmpty)
                return outcome == "unmarked" ? [] : ["青岚", "Mera", "Pip", "Kite", "OtherProject"]
            })
        let session = AstraDictationReview.Session(
            request: { _, _, hints in
                calls.append("audio")
                #expect(hints.spellings == (outcome == "noContext" ? [] : names))
                #expect(hints.dictionaryMatches.isEmpty)
                if outcome == "cancelled" { controller.dismiss(newRecording: true) }
                if outcome == "failed" { return .init(failure: .timeout) }
                return .init(edits: [], returnedCount: outcome == "filtered" ? 1 : 0)
            }, cancel: {})
        controller.begin(
            id: "sample", original: draft, editor: scene.editor,
            astra: {
                defer { finished = true }
                return await AstraDictationReview.review(
                    audio: Data([0, 0]), text: draft, raw: draft, temporary: snapshot,
                    dictionary: dictionary, learning: learning, session: session, enabled: { true })
            }, cancelAstra: { released = true },
            didKeep: { learning.keep($0, in: dictionary, corrected: $1) },
            didChange: { _, _ in Issue.record("Unexpected change to an unchanged draft") })
        try await scene.wait { finished && released }
        await learning.work?.value
        let classified = outcome == "unchanged" || outcome == "unmarked"
        #expect(calls == (classified ? ["audio", "classify"] : ["audio"]))
        let expected = outcome == "unchanged" ? ["青岚", "Mera"] : []
        #expect(dictionary.entries.map(\.term) == expected)
        #expect(dictionary.entries.allSatisfy { $0.source == .automatic })
        #expect(scene.strip == nil && scene.input.insertions == 0)
    }

    @Test(arguments: [false, true])
    func teamCreditsAreClassifiedOnlyAfterVerifiedAstraReplacement(_ includeProject: Bool) async throws {
        let people = ["Mivo Nerr", "Talo Zenn"]
        let names = includeProject ? people + ["RilloDock"] : people
        let draft = "项目日报：米沃宁开发，塔洛森验收，" + (includeProject ? "瑞洛已上线。" : "已完成布暑。")
        let revised = "项目日报：Mivo Nerr开发，Talo Zenn验收，" + (includeProject ? "RilloDock已上线。" : "已完成部署。")
        let edits: [DictationTranscript.AstraReview.Edit] = [
            .init(original: "米沃宁", replacement: "Mivo Nerr"),
            .init(original: "塔洛森", replacement: "Talo Zenn"),
            includeProject ? .init(original: "瑞洛", replacement: "RilloDock") : .init(original: "布暑", replacement: "部署"),
        ]
        let trace = ContextTrace()
        let context = await recordedContext(names + ["Varo Dell"], trace: trace)
        let dictionary = ProofreadingDictionary()
        let scene = ReviewScene(text: draft)
        var classified = false
        let learning = DictionaryLearning { text, hints, corrections in
            classified = true
            #expect(scene.input.string == revised && text == revised)
            #expect(dictionary.entries.isEmpty)
            #expect(hints == names)
            #expect(corrections == edits.map(\.replacement))
            return names
        }
        let controller = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: {})
        defer { controller.dismiss() }
        controller.begin(
            id: "credits", original: draft, editor: scene.editor,
            astra: {
                await AstraDictationReview.review(
                    audio: Data([0, 0]), text: draft, raw: draft, temporary: context,
                    dictionary: dictionary, learning: learning,
                    session: .init(
                        request: { _, text, hints in
                            #expect(text == draft && hints.spellings == names + ["Varo Dell"])
                            return .init(edits: edits)
                        }, cancel: {}),
                    enabled: { true })
            },
            autoReplace: { true }, status: { trace.status($0.rawValue) },
            didKeep: { learning.keep($0, in: dictionary, corrected: $1) },
            didUndo: { learning.undo(in: dictionary) }, didChange: { _, after in trace.editorText(after) })
        try await scene.wait { scene.strip?.buttons.count == 1 && scene.input.string == revised }
        await learning.work?.value
        #expect(trace.entry.valid == 3 && trace.entry.status == "applied")
        #expect(trace.entry.inEditor == names)
        #expect(classified)
        #expect(dictionary.entries.map(\.term) == names)
        #expect(dictionary.entries.allSatisfy { $0.source == .automatic })
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { scene.strip == nil }
        #expect(scene.input.string == draft && dictionary.entries.isEmpty)
    }

    @Test func repeatedProductAndPersonWaitForClassificationWithoutBlockingUndo() async throws {
        let draft = "林小峰完成了 Play Android 的 Google Play 展示页面。"
        let dictionary = ProofreadingDictionary()
        let corrected = "Lin Xiaofeng完成了 Playzz Android 的 Google Play 展示页面。"
        let terms = ["Lin Xiaofeng", "Android", "Google Play"]
        let context = await recordedContext(terms)
        let pause = PreviewPause()
        let learning = DictionaryLearning(classify: { text, hints, corrections in
            #expect(text == corrected)
            #expect(hints == terms && corrections == ["Lin Xiaofeng", "Playzz"])
            await pause.wait()
            return ["Playzz", "Lin Xiaofeng", "Other", "Playz"]
        })
        let scene = ReviewScene(text: draft)
        let controller = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: {})
        defer {
            controller.dismiss()
            pause.resume()
        }
        let reply = #"{"edits":[["林小峰","Lin Xiaofeng"],["Play","Playzz","完成了 Play Android"]]}"#
        let answer = try AstraWordReviewExchange.parse(reply, transcript: draft)
        controller.begin(
            id: "product", original: draft, editor: scene.editor,
            astra: {
                await AstraDictationReview.review(
                    audio: Data([0, 0]), text: draft, raw: draft,
                    temporary: context, dictionary: dictionary, learning: learning,
                    session: .init(
                        request: { _, _, hints in
                            #expect(hints.spellings == terms && hints.dictionaryMatches.isEmpty)
                            return answer
                        }, cancel: {}),
                    enabled: { true })
            },
            autoReplace: { true }, didKeep: { learning.keep($0, in: dictionary, corrected: $1) },
            didUndo: { learning.undo(in: dictionary) }, didChange: { _, _ in })
        try await scene.wait { pause.waiting && scene.strip?.buttons.count == 1 }
        #expect(scene.input.string == corrected)
        #expect(dictionary.entries.isEmpty)
        pause.resume()
        await learning.work?.value
        #expect(Set(dictionary.entries.map(\.term)) == ["Lin Xiaofeng", "Playzz"])
        #expect(dictionary.entries.allSatisfy { $0.source == .automatic })
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { scene.strip == nil }
        #expect(scene.input.string == draft && dictionary.entries.isEmpty)
    }

    @Test(arguments: ["noPrivateNames", "classificationFailure"])
    func legacyHintsAndOrdinaryCorrectionsCannotAddUncollectedWords(_ outcome: String) async throws {
        let draft = "安卓版的谷歌普雷页面上线，原形改好了。"
        let corrected = "Android版的Google Play页面上线，原型改好了。"
        let hints = ["Android", "Google Play"]
        let context = await recordedContext(hints)
        let dictionary = ProofreadingDictionary()
        var checked = false
        let learning = DictionaryLearning(classify: { text, visible, corrections in
            checked = true
            #expect(text == corrected)
            #expect(visible == hints && corrections == hints + ["原型"])
            return outcome == "classificationFailure" ? nil : []
        })
        let scene = ReviewScene(text: draft)
        let controller = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: {})
        defer { controller.dismiss() }
        let reply = #"""
            {"edits":[["安卓","Android"],["谷歌普雷","Google Play"],["原形","原型"]],
             "terms":["Android","Google Play","原型"]}
            """#
        let answer = try AstraWordReviewExchange.parse(reply, transcript: draft)
        controller.begin(
            id: "public", original: draft, editor: scene.editor,
            astra: {
                await AstraDictationReview.review(
                    audio: Data([0, 0]), text: draft, raw: draft, temporary: context,
                    dictionary: dictionary, learning: learning,
                    session: .init(
                        request: { _, _, sent in
                            #expect(sent.spellings == hints)
                            return answer
                        }, cancel: {}),
                    enabled: { true })
            },
            autoReplace: { true }, didKeep: { learning.keep($0, in: dictionary, corrected: $1) }, didChange: { _, _ in }
        )
        try await scene.wait { scene.input.string == corrected && scene.strip?.buttons.count == 1 }
        await learning.work?.value
        #expect(checked && dictionary.entries.isEmpty)
    }

    @Test(arguments: ["expire", "undo", "pendingUndo", "staleUndo", "typing", "newRecording"])
    func learnsOnVerifiedReplacementAndRollsBackOnlyOnVerifiedUndo(_ end: String) async throws {
        let draft = "Mass Rec 和青兰给 Mera 做个原形。"
        let dictionary = ProofreadingDictionary()
        let pause = PreviewPause()
        let applied = end == "expire" ? ["Mashreq", "Mera"] : ["Mashreq", "青岚", "Mera"]
        let learning = DictionaryLearning(classify: { text, hints, corrections in
            #expect(text.contains("青岚") == (end != "expire"))
            #expect(hints == applied)
            #expect(corrections == (end == "expire" ? ["Mashreq", "原型"] : ["Mashreq", "青岚", "原型"]))
            await pause.wait()
            return ["Mashreq", "青岚", "Mera"]
        })
        let context = await recordedContext(["Mashreq", "青岚", "Mera"])
        let scene = ReviewScene(text: draft)
        let deadline = PreviewPause()
        let controller = DictationReviewController(
            surface: scene, copy: { _ in false }, previewPause: {},
            waitForExpiry: { duration in
                if duration == .seconds(5) { return await deadline.wait() }
                try? await Task.sleep(for: duration)
            })
        defer {
            controller.dismiss()
            deadline.resume()
            pause.resume()
        }
        controller.begin(
            id: "review", original: draft, editor: scene.editor,
            astra: {
                await AstraDictationReview.review(
                    audio: Data([0, 0]), text: draft, raw: draft, temporary: context, dictionary: dictionary,
                    learning: learning,
                    session: .init(
                        request: { _, _, _ in
                            .init(
                                edits: [
                                    .init(original: "Mass Rec", replacement: "Mashreq"),
                                    .init(original: "青兰", replacement: "青岚"),
                                    .init(original: "原形", replacement: "原型"),
                                ])
                        }, cancel: {}),
                    enabled: { true })
            },
            autoReplace: { end != "expire" },
            didKeep: { learning.keep($0, in: dictionary, corrected: $1) },
            didUndo: { learning.undo(in: dictionary) }, didChange: { _, _ in })
        if end == "expire" {
            try await scene.wait { scene.strip?.buttons.count == 4 }
            let skips = try #require(scene.strip).buttons.filter { $0.title == "×" }
            try #require(skips.count == 3)
            skips[1].performClick(nil)
            #expect(dictionary.entries.isEmpty)
            scene.strip?.buttons.first?.performClick(nil)
        }
        try await scene.wait { deadline.waiting && pause.waiting }
        #expect(dictionary.entries.isEmpty)
        if !["pendingUndo", "typing", "newRecording"].contains(end) {
            pause.resume()
            await learning.work?.value
            #expect(dictionary.entries.map(\.term) == applied)
        }
        #expect(scene.input.string.contains("Mashreq"))
        switch end {
        case "expire": deadline.resume()
        case "staleUndo":
            scene.input.string = scene.input.string.replacingOccurrences(of: "Mashreq", with: "Altered")
            scene.strip?.buttons.first?.performClick(nil)
        case "undo", "pendingUndo": scene.strip?.buttons.first?.performClick(nil)
        case "newRecording": controller.dismiss(newRecording: true)
        default: scene.onInput?()
        }
        try await scene.wait { scene.strip == nil }
        deadline.resume()
        pause.resume()
        await learning.work?.value
        try await scene.wait { deadline.finished }
        let undone = end == "undo" || end == "pendingUndo"
        let expected = undone ? [] : applied
        #expect(dictionary.entries.map(\.term) == expected)
        #expect(dictionary.entries.allSatisfy { $0.source == .automatic })
        if !expected.isEmpty {
            #expect(dictionary.hints(raw: "Mass Rec", draft: "Mass Rec") == ["Mashreq"])
            if end != "expire" {
                #expect(dictionary.hints(raw: "青兰", draft: "青兰") == ["青岚"])
            }
        }
        if undone { #expect(scene.input.string == draft) }
        if end == "staleUndo" { #expect(scene.input.string.hasPrefix("Altered")) }
    }

    @Test func acceptingReplaceOrUndoStopsTheStripDeadlineDuringVerification() async throws {
        let scene = ReviewScene(text: sample)
        let offer = PreviewPause()
        let undo = PreviewPause()
        let verification = PreviewPause()
        let review = DictationReviewController(
            surface: scene, copy: { _ in false },
            waitForExpiry: { duration in
                if duration == .seconds(15) { return await offer.wait() }
                if duration == .seconds(5) { return await undo.wait() }
                try? await Task.sleep(for: duration)
            })
        defer {
            review.dismiss()
            offer.resume()
            undo.resume()
            verification.resume()
        }
        let local = scene.editor
        let editor = DictationEditor(
            locate: local.locate,
            replace: { before, after in
                await verification.wait()
                return await local.replace(before, after)
            }, confirmsDraft: local.confirmsDraft, usesKeyboardVerification: true)
        var statuses = [DictationReviewStatus]()
        review.begin(
            id: "id", original: sample, editor: editor, astra: { .init(edits: sampleEdits) },
            status: { statuses.append($0) }, didChange: { _, _ in })
        for deadline in [offer, undo] {
            try await scene.wait { deadline.waiting }
            let button = try #require(scene.strip?.buttons.first)
            button.performClick(nil)
            try await scene.wait { verification.waiting }
            deadline.resume()
            try await scene.wait { deadline.finished }
            #expect(scene.onInput != nil && scene.strip != nil)
            verification.resume()
        }
        try await scene.wait { scene.strip == nil }
        #expect(statuses == [.checking, .offered, .applied, .undone])
        #expect(scene.input.string == sample && scene.input.insertions == 2)
    }

    @Test func automaticReviewAppliesAndUndoesEveryEditBeyondTheVisibleStrip() async throws {
        let edits = (1...9).map { DictationTranscript.AstraReview.Edit(original: "v\($0)", replacement: "ver0\($0)") }
        let draft = edits.map(\.original).joined(separator: " ")
        let revised = edits.map(\.replacement).joined(separator: " ")
        let scene = ReviewScene(text: draft)
        let review = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: {})
        defer { review.dismiss() }
        review.begin(
            id: "id", original: draft, editor: scene.editor,
            astra: { .init(edits: edits) }, autoReplace: { true }, didChange: { _, _ in })
        try await scene.wait { scene.overlay?.applied == true }
        let strip = try #require(scene.strip)
        let viewport = try #require(strip.scroll)
        let last = try #require(strip.originalMarks[edits.count - 1])
        #expect(last.frame.minX > viewport.documentVisibleRect.maxX)
        #expect(strip.originalMarks.count == edits.count)
        #expect(scene.input.string == revised && scene.input.insertions == 1)
        let undo = try #require(strip.buttons.first)
        #expect(strip.bounds.contains(undo.frame))
        undo.performClick(nil)
        try await scene.wait { scene.strip == nil }
        #expect(scene.input.string == draft && scene.input.insertions == 2)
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
            id: "id", original: sample, editor: .local(scene.input, start: 0) { _ in pause.focused },
            astra: { .init(edits: [.init(original: "原形", replacement: "原型")]) },
            autoReplace: { pause.permitted }, status: { result = $0 },
            didChange: { _, _ in Issue.record("Stale history write") })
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
        default:
            review.begin(
                id: "new", original: sample, editor: scene.editor, astra: { .init(edits: []) },
                didChange: { _, _ in Issue.record("Wrong target") })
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

    @Test(arguments: ["edit", "revision", "unchanged", "optOut", "typing", "next", "astraFailed"], [true, false])
    func everyEligibleDraftUsesAstraOnceRegardlessOfRisk(_ outcome: String, _ flagged: Bool) async throws {
        let draft = "用 Runecast 记笔记。"
        let raw = "嗯，用 Runecast 记笔记。"
        let revision = "用 Raycast 记笔记。"
        let scene = ReviewScene(text: draft)
        let audio = PreviewPause()
        let preview = PreviewPause()
        var audioCalls = 0
        var returned = false
        var closed = 0
        let driver = AstraDictationReview(
            enabled: { true },
            prepare: {
                .init(
                    request: { pcm, text, _ in
                        audioCalls += 1
                        #expect(pcm == Data([1, 2, 3, 4]) && text == draft)
                        await audio.wait()
                        if outcome == "astraFailed" { return .init(failure: .timeout) }
                        if outcome == "unchanged" { return .init(edits: []) }
                        if outcome == "revision" { return .init(polishedText: revision) }
                        return .init(edits: [.init(original: "Runecast", replacement: "Raycast")])
                    }, cancel: { closed += 1 })
            })
        let review = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: preview.wait)
        defer {
            review.dismiss()
            audio.resume()
            preview.resume()
        }
        let capsule = DictationModel()
        capsule.begin()
        let id = capsule.id
        capsule.finishing(reviewing: true)
        _ = try #require(capsule.takeTextForInsertion(scored(draft, id: id)))
        capsule.waitForReview(id: id)
        #expect(capsule.visible && capsule.caption?.text(in: .chinese) == "校对中")
        driver.begin(id: id)
        driver.append(Data([1, 2, 3, 4]), id: id)
        driver.seal(id: id)
        driver.stageDraft(raw, id: id)
        var statuses = [DictationReviewStatus]()
        review.begin(
            id: id, original: draft, editor: scene.editor,
            astra: {
                defer { returned = true }
                return await driver.finish(
                    id: id, text: draft, risk: .init(score: flagged ? 0.9 : 0.01, suspects: []),
                    transcript: flagged ? "嗯，用Runecast记笔记。" : nil)
            }, cancelAstra: { driver.cancel(id: id) }, autoReplace: { true },
            status: {
                statuses.append($0)
                capsule.reviewStatus($0, id: id)
            },
            didChange: { before, after in
                #expect(outcome == "revision")
                #expect((before == draft && after == revision) || (before == revision && after == draft))
            })
        #expect(!audio.waiting)
        try await scene.wait { audio.waiting }
        #expect(capsule.phase == .reviewing && capsule.caption?.text(in: .chinese) == "校对中")
        #expect(audioCalls == 1)
        #expect(statuses == [.checking])

        if outcome == "typing" { scene.onInput?() }
        if outcome == "next" { review.dismiss(newRecording: true) }
        if outcome == "optOut" { driver.cancel(id: id) }
        // Even a service that returns after cancellation cannot apply an edit.
        audio.resume()
        try await scene.wait { returned && audio.finished && closed == 1 }
        #expect(audioCalls == 1)
        let expected: DictationReviewStatus =
            switch outcome {
            case "typing": .interrupted
            case "next": .newRecording
            case "astraFailed": .astraTimedOut
            case "optOut": .astraUnavailable
            case "unchanged": .astraUnchanged
            case "revision": .applied
            default: .previewing
            }
        try await scene.wait { statuses.last == expected }
        let failed = expected == .astraTimedOut || expected == .astraUnavailable
        #expect(capsule.phase == (failed ? .reviewFailed : .hidden))
        if expected == .applied {
            #expect(statuses == [.checking, .applied] && !preview.waiting)
            #expect(scene.input.string == revision && scene.input.insertions == 1)
            let undo = try #require(scene.strip?.buttons.first)
            #expect(undo.title == "撤销")
            undo.performClick(nil)
            try await scene.wait { statuses.last == .undone }
            #expect(scene.input.string == draft && scene.input.insertions == 2 && audioCalls == 1)
        } else {
            if expected == .previewing {
                try await scene.wait { preview.waiting }
                #expect(scene.strip != nil)
            } else {
                #expect(statuses == [.checking, expected])
                #expect(scene.strip == nil && scene.onInput == nil)
            }
            #expect(scene.input.string == draft && scene.input.insertions == 0)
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
            id: "id", original: sample, editor: scene.editor,
            astra: {
                await response.wait()
                return .init(edits: [.init(original: "原形", replacement: "原型")])
            }, autoReplace: { true }, status: { result = $0 },
            didChange: { _, _ in Issue.record("Interrupted review changed history") })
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
            id: "id", original: sample, editor: editor,
            astra: { .init(edits: [.init(original: "原形", replacement: "原型")]) },
            autoReplace: { reason != "manual" }, didChange: { _, _ in Issue.record("Unexpected history update") })
        try await scene.wait { scene.strip != nil }
        #expect(scene.strip?.buttons.first?.title == (reason == "copy" ? "复制修改稿" : "替换"))
        #expect(scene.input.insertions == 0)
    }

    @Test func capsuleClosesAfterAstraAndStaysClosedThroughApprovalAndUndo() async throws {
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
        let event = scored(draft, id: id)
        _ = try #require(capsule.takeTextForInsertion(event))
        capsule.waitForReview(id: id)
        review.begin(
            id: id, original: draft, editor: scene.editor,
            astra: {
                requests += 1
                #expect(capsule.phase == .reviewing && scene.strip == nil)
                return .init(edits: [.init(original: "媒介", replacement: "major")])
            },
            status: { status in
                capsule.reviewStatus(status, id: id)
                reports.append(status)
            }, didChange: { _, _ in })
        try await scene.wait { scene.strip != nil }
        #expect(requests == 1)
        #expect(reports == [.checking, .offered])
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
        #expect(reports == [.checking, .offered, .applied, .undone])
        #expect(!capsule.visible)
    }

    @Test(arguments: ["stale", "mismatch", "cancel"])
    func astraNeverReceivesAnUnverifiedOrCancelledDraft(_ mode: String) async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        let verification = PreviewPause()
        defer {
            verification.resume()
            review.dismiss()
        }
        var editor = DictationEditor.local(scene.input, start: 0) { _ in mode != "stale" }
        if mode == "cancel" {
            editor.confirmsDraft = { _ in
                await verification.wait()
                return true
            }
        }
        var released = false
        var statuses: [DictationReviewStatus] = []
        review.begin(
            id: "id", original: mode == "mismatch" ? final : sample, editor: editor,
            astra: {
                Issue.record("Unverified draft sent to Astra")
                return .init(edits: [])
            }, cancelAstra: { released = true }, status: { statuses.append($0) },
            didChange: { _, _ in Issue.record("Unverified history change") })
        if mode == "cancel" {
            try await scene.wait { verification.waiting }
            review.dismiss()
            verification.resume()
            try await scene.wait { verification.finished }
        }
        try await scene.wait { released }
        #expect(!statuses.contains(.checking))
        if mode != "cancel" { #expect(statuses == [.stale]) }
        #expect(scene.strip == nil && scene.input.insertions == 0)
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
        var released = false
        var returned = false
        review.begin(
            id: "id", original: sample, editor: scene.editor,
            astra: {
                await withCheckedContinuation { resume = $0 }
                returned = true
                return .init(edits: [.init(original: "飞叔", replacement: "飞书")])
            }, cancelAstra: { released = true },
            status: { statuses.append($0) }, didChange: { _, _ in })
        try await scene.wait { resume != nil }
        if dismissed { review.dismiss(newRecording: true) } else { scene.input.string = "changed" }
        resume?.resume()
        resume = nil
        try await scene.wait { released && returned }
        #expect(statuses == [.checking, dismissed ? .newRecording : .stale])
        #expect(scene.strip == nil)
        #expect(scene.input.string == (dismissed ? sample : "changed"))
        #expect(scene.input.insertions == 0)
    }

    @Test func astraFailuresAndEmptyResultsKeepTheOriginal() async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        let cases: [(DictationTranscript.AstraReview, DictationReviewStatus)] = [
            (.init(edits: [], returnedCount: 1), .filtered), (.init(failure: .tooLong), .tooLong),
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
                id: "id", original: sample, editor: scene.editor, astra: { response },
                status: { reports.append($0) }, didChange: { _, _ in })
            try await scene.wait { reports.count >= 2 }
            #expect(reports == [.checking, expected])
            #expect(scene.strip == nil)
            #expect(scene.input.string == sample)
        }
    }

    @Test(arguments: [true, false])
    func onlyTheFirstCompleteDraftCanClaimInsertion(astraFirst: Bool) throws {
        let model = DictationModel()
        model.begin()
        model.finishing(reviewing: true)
        var raw = DictationTranscript(text: sample, id: model.id)
        raw.polishing = true
        raw.recognitionMS = 310
        let local = scored(approved, id: model.id)
        #expect(model.reviewedDraft(final, for: raw, automatic: true) == nil)
        raw.canDeliverReview = true
        #expect(model.reviewedDraft(final, for: raw, automatic: false) == nil)
        #expect(model.reviewedDraft("  ", for: raw, automatic: true) == nil)
        if astraFirst {
            let first = try #require(model.reviewedDraft(final, for: raw, automatic: true))
            #expect(first.recognitionMS == raw.recognitionMS && first.polishMS == nil)
            #expect(model.takeTextForInsertion(first) == final)
        } else {
            #expect(model.takeTextForInsertion(local) == approved)
        }
        #expect(model.takeTextForInsertion(local) == nil)
        #expect(model.reviewedDraft(final, for: raw, automatic: true) == nil)
        model.begin()
        model.finishing()
        #expect(model.reviewedDraft(final, for: raw, automatic: true) == nil)
    }

    @Test(arguments: [true, false], [true, false])
    func alreadyDeliveredRevisionVerifiesNamesWithoutRepeatingTheWrite(unchanged: Bool, keyboard: Bool) async throws {
        let original = "Use Ray Kast."
        let revised = "Use Raycast."
        let scene = ReviewScene(text: unchanged ? revised : revised + " More.")
        let review = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: {})
        defer { review.dismiss() }
        var kept = [String]()
        var reports = [DictationReviewStatus]()
        var editor = scene.editor
        if keyboard {
            editor.usesKeyboardVerification = true
            editor.reviewOwnDraft = { true }
        }
        review.begin(
            id: "direct", original: revised, editor: editor, reviewedOriginal: original,
            astra: {
                Issue.record("Do not request a second review")
                return .init(failure: .invalid)
            },
            autoReplace: { true }, status: { reports.append($0) },
            didKeep: { text, words in
                #expect(unchanged)
                #expect(text == revised)
                kept = words
            },
            didChange: { _, _ in Issue.record("The reviewed text was already inserted") })
        try await scene.wait { !reports.isEmpty }
        #expect(reports == (unchanged ? [.applied] : [.stale]))
        #expect(kept == (unchanged ? ["Raycast"] : []))
        #expect(scene.strip == nil)
        #expect(scene.input.string == (unchanged ? revised : revised + " More."))
    }

    @Test func localPolishFinishesFirstAndClaimsTheFinalInsertionOnce() {
        let model = DictationModel()
        model.begin()
        model.finishing()
        var raw = DictationTranscript(text: "呃，" + sample, id: model.id)
        raw.polishing = true
        #expect(!model.canReview(raw, enabled: true, sensitive: false))
        model.heard(raw)
        #expect(model.takeTextForInsertion(raw) == nil)
        var value = scored(sample, id: model.id)
        value.reviewTranscript = raw.text
        value.polishFailed = true
        #expect(model.canReview(value, enabled: true, sensitive: false))
        value.reviewRisk = nil
        #expect(!model.canReview(value, enabled: true, sensitive: false))
        value.polishFailed = false
        value.reviewRisk = .init(score: 0.9, suspects: [])
        #expect(!model.canReview(value, enabled: true, sensitive: true))
        #expect(model.canReview(value, enabled: true, sensitive: false))
        #expect(model.takeTextForInsertion(value) == sample)
        #expect(model.takeTextForInsertion(value) == nil)
    }

    @Test func proofreadingNeverInsertsTheDraftBeforePolishFinishes() {
        let model = DictationModel()
        model.begin()
        model.finishing()
        var raw = DictationTranscript(text: sample, id: model.id)
        raw.polishing = true
        #expect(!model.canReview(raw, enabled: true, sensitive: false))
        #expect(model.takeTextForInsertion(raw) == nil)
        #expect(model.owns(raw))
        var result = scored(final, id: model.id)
        #expect(!model.canReview(result, enabled: false, sensitive: false))
        #expect(!model.canReview(result, enabled: true, sensitive: true))
        result.unconfirmed = "…"
        #expect(!model.canReview(result, enabled: true, sensitive: false))
        result.unconfirmed = ""
        #expect(model.takeTextForInsertion(result) == final)
        #expect(!model.owns(result))
        model.begin(.task)
        result.id = model.id
        #expect(!model.canReview(result, enabled: true, sensitive: false))
    }

    @Test func realTextViewKeepsTheNameAndUndoesOneBatch() async throws {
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
        var statuses: [DictationReviewStatus] = []
        review.begin(
            id: "A", original: sample, editor: scene.editor, astra: { .init(edits: sampleEdits) },
            status: { statuses.append($0) },
            didChange: { history.revise(id: "A", from: $0, to: $1) })
        try await scene.wait { scene.strip != nil }
        let strip = try #require(scene.strip)
        #expect(strip.frame.height == 32)
        #expect(strip.buttons.count == 4)
        #expect(scene.input.string == sample)
        #expect(scene.input.insertions == 0)
        try await scene.wait { scene.overlay?.words.count == 3 }
        try scene.save("corrections")
        let skips = strip.buttons.filter { $0.title == "×" }
        #expect(skips.count == 3)
        skips[1].performClick(nil)
        #expect(scene.input.string == sample)
        #expect(scene.input.insertions == 0)
        #expect(scene.strip?.buttons.first?.title == "替换")
        try await scene.wait { scene.overlay?.words.count == 2 }
        try scene.save("excluded")
        let apply = try #require(scene.strip?.buttons.first)
        apply.performClick(nil)
        apply.performClick(nil)
        try await scene.wait { scene.strip?.buttons.first?.title == "撤销" }
        #expect(scene.input.insertions == 1)
        #expect(scene.input.string == approved)
        #expect(scene.input.selectedRange().location == approved.utf16.count)
        #expect(history.items.map(\.text) == [approved])
        try await scene.wait { scene.overlay?.applied == true }
        try scene.save("applied")
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { scene.strip == nil }
        #expect(statuses == [.checking, .offered, .applied, .undone])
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
            var editor = DictationEditor.local(scene.input, start: 0) { _ in true }
            let measure = editor.highlightBounds
            editor.highlightBounds = { text, ranges in
                await measure(text, ranges.filter { $0.key < located })
            }
            review.begin(
                id: "id", original: draft, editor: editor,
                astra: {
                    .init(edits: [
                        .init(original: "Rain Cast", replacement: "Raycast"),
                        .init(original: "Click House", replacement: "ClickHouse"),
                    ])
                }, didChange: { _, _ in })
            try await scene.wait { scene.highlighted == located }
            let strip = try #require(scene.strip)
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
            id: "id", original: draft, editor: scene.editor,
            astra: {
                .init(edits: [
                    .init(original: "Rain Cast", replacement: "Raycast"),
                    .init(original: "Click House", replacement: "ClickHouse"),
                ])
            }, didChange: { _, _ in })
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
        review.begin(
            id: "a", original: sample, editor: editor, astra: { .init(edits: sampleEdits) },
            didChange: { _, _ in Issue.record("Stale write") })
        try await scene.wait { resume != nil }
        let obsolete = try #require(scene.approve)
        let obsoleteDismiss = try #require(scene.onInput)
        review.dismiss()
        editor.highlightBounds = { _, _ in [:] }
        review.begin(
            id: "b", original: sample, editor: editor, astra: { .init(edits: sampleEdits) },
            didChange: { _, _ in Issue.record("Stale write") })
        try await scene.wait { scene.approve != nil }
        obsolete()
        obsoleteDismiss()
        #expect(scene.strip != nil && scene.approve != nil)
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
            }, confirmsDraft: { _ in true })
        review.begin(
            id: "A", original: sample, editor: editor, astra: { .init(edits: sampleEdits) },
            didKeep: { _, _ in Issue.record("Copied text was learned") },
            didChange: { _, _ in Issue.record("Copy changed history") })
        try await scene.wait { scene.strip != nil }
        #expect(scene.strip?.buttons.first?.title == "复制修改稿")
        #expect(scene.approve == nil)
        #expect(copies.isEmpty)
        try scene.save("copy")
        scene.strip?.buttons.first?.performClick(nil)
        try await scene.wait { !copies.isEmpty }
        #expect(copies == ["我先把交互原型发给小周，确认后再同步到飞书群里。"])
        #expect(scene.input.string == sample)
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
            }, confirmsDraft: { _ in true })
        review.begin(
            id: "A", original: sample, editor: editor, astra: { .init(edits: sampleEdits) },
            didChange: { _, _ in Issue.record("Unexpected history write") })
        try await scene.wait { scene.strip?.buttons.first?.title == "复制修改稿" }
        scene.strip?.buttons.last?.performClick(nil)
        try await scene.wait { scene.strip?.buttons.first?.title == "替换" }
        #expect(scene.input.string == sample)
    }

    @Test func workspaceChangesDismissOnlyVisibleStripsUnlessTheSessionOrDisplayGoesInactive() {
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
            #expect(!DictationReviewWindow.shouldDismiss(for: name, hasPanel: false))
            #expect(DictationReviewWindow.shouldDismiss(for: name, hasPanel: true))
        }
        for name in [NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.screensDidSleepNotification] {
            #expect(DictationReviewWindow.shouldDismiss(for: name, hasPanel: false))
            #expect(DictationReviewWindow.shouldDismiss(for: name, hasPanel: true))
        }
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
            id: "id", original: draft, editor: editor,
            astra: {
                .init(edits: [
                    .init(original: "Celia Murphy", replacement: "Cillian Murphy"),
                    .init(original: "Sofia Rona", replacement: "Saoirse Ronan"),
                ])
            }, didChange: { _, _ in })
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

    @Test func automaticWebReviewPastesAcrossABlankLineAndUndoesOnce() async throws {
        let prefix = "👩🏽‍💻 已有文字。"
        let suffix = " 后续文字。"
        let start = prefix.utf16.count
        let draft = "先测试 润卡。\n\n再打开 克里克 的设置。"
        let revised = "先测试 Raycast。\n\n再打开 ClickHouse 的设置。"
        let scene = ReviewScene(text: prefix + draft + suffix)
        let input = scene.input
        input.setSelectedRange(NSRange(location: start + draft.utf16.count, length: 0))
        let local = DictationEditor.local(input, start: start) { _ in true }
        let editor = DictationEditor(
            locate: { before, after in
                guard let edit = DictationEditor.Edit(start: start, before: before, after: after),
                    let inverse = DictationEditor.Edit(start: start, before: after, after: before)
                else { return nil }
                return .init(anchor: nil, canReplace: edit.canPaste, canUndo: inverse.canPaste)
            },
            replace: { before, after in
                guard let edit = DictationEditor.Edit(start: start, before: before, after: after),
                    edit.canPaste, !edit.canType, await local.confirmsDraft(before)
                else { return .unsupported }
                input.setSelectedRange(edit.range)
                #expect(input.selectedRange().location == start + "先测试 ".utf16.count)
                #expect(edit.replacement.contains("。\n\n再打开 "))
                input.insertText(edit.replacement, replacementRange: input.selectedRange())
                input.setSelectedRange(NSRange(location: edit.revisedEnd, length: 0))
                return await local.confirmsDraft(after) ? .changed : .uncertain
            }, confirmsDraft: local.confirmsDraft)
        let review = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: {})
        defer { review.dismiss() }
        var statuses = [DictationReviewStatus]()
        review.begin(
            id: "id", original: draft, editor: editor,
            astra: {
                .init(edits: [
                    .init(original: "润卡", replacement: "Raycast"),
                    .init(original: "克里克", replacement: "ClickHouse"),
                ])
            }, autoReplace: { true }, status: { statuses.append($0) }, didChange: { _, _ in })
        try await scene.wait { statuses.last == .applied }
        #expect(input.string == prefix + revised + suffix && input.insertions == 1)
        let undo = try #require(scene.strip?.buttons.first)
        #expect(undo.title == "撤销")
        undo.performClick(nil)
        try await scene.wait { statuses.last == .undone }
        #expect(input.string == prefix + draft + suffix && input.insertions == 2)
        #expect(statuses == [.checking, .previewing, .applied, .undone])
    }

    @Test func webPasteAllowsReflowAndRejectsOtherControls() throws {
        for separator in ["\n", "\n\n", "\r\n", "\r\n\r\n", "\t", "\r", "\u{2028}", "\n\t"] {
            let edit = try #require(
                DictationEditor.Edit(start: 2, before: "a" + separator + "b", after: "x" + separator + "y"))
            #expect(!edit.canType)
            #expect(edit.canPaste == ["\n", "\n\n", "\r\n", "\r\n\r\n"].contains(separator))
        }
        for after in ["x\ny", "x\r\n\r\ny", "x\n\n\ny"] {
            for before in ["a\n\nb", "ab"] {
                let edit = try #require(DictationEditor.Edit(start: 0, before: before, after: after))
                let undo = try #require(DictationEditor.Edit(start: 0, before: after, after: before))
                #expect(edit.canPaste && !edit.canType)
                #expect(undo.canType || undo.canPaste)
            }
        }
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

    @Test(arguments: [false, true])
    func verifiedTextUpdatesHistoryAndLearningWhenCaretRestorationFails(duringUndo: Bool) async throws {
        let scene = ReviewScene(text: sample)
        let history = OpenHootInputHistory()
        history.record(sample, id: "id")
        let local = scene.editor
        let editor = DictationEditor(
            locate: local.locate,
            replace: { before, after in
                guard await local.confirmsDraft(before),
                    let edit = DictationEditor.Edit(start: 0, before: before, after: after)
                else { return .stale }
                if duringUndo && before == sample { return await local.replace(before, after) }
                scene.input.insertText(edit.replacement, replacementRange: edit.range)
                let caret = edit.range.location + edit.replacement.utf16.count
                scene.input.setSelectedRange(NSRange(location: caret, length: 0))
                #expect(scene.input.selectedRange().location != edit.revisedEnd)
                return scene.input.string == after ? .changedWithoutEndCaret : .uncertain
            }, confirmsDraft: local.confirmsDraft)
        let review = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: {})
        defer { review.dismiss() }
        var statuses = [DictationReviewStatus]()
        var retained: [String] = []
        var undos = 0
        review.begin(
            id: "id", original: sample, editor: editor,
            astra: { .init(edits: [sampleEdits[0]]) }, autoReplace: { true },
            status: { statuses.append($0) },
            didKeep: { text, _ in retained.append(text) }, didUndo: { undos += 1 },
            didChange: { history.revise(id: "id", from: $0, to: $1) })
        try await scene.wait { statuses.last == .applied }
        #expect(scene.input.string == sample.replacingOccurrences(of: "原形", with: "原型"))
        #expect(history.items.map(\.text) == [scene.input.string])
        #expect(retained == [scene.input.string] && undos == 0)
        if duringUndo {
            let undo = try #require(scene.strip?.buttons.first)
            undo.performClick(nil)
            try await scene.wait { statuses.last == .undone }
            #expect(scene.input.string == sample && history.items.map(\.text) == [sample])
        }
        #expect(scene.strip == nil && scene.onInput == nil)
        #expect(scene.input.insertions == (duringUndo ? 2 : 1))
        #expect(retained.count == 1 && undos == (duringUndo ? 1 : 0))
    }

    @Test(arguments: ["undo", "typing", "targetChanged"])
    func unconfirmedKeyboardPasteOffersOnlyAConditionalUndo(_ scenario: String) async throws {
        let scene = ReviewScene(text: sample)
        let local = scene.editor
        let review = DictationReviewController(surface: scene, copy: { _ in false }, previewPause: {})
        defer { review.dismiss() }
        var active = true
        var dispatches = 0
        let editor = DictationEditor(
            locate: local.locate,
            replace: { before, after in
                guard active, await local.replace(before, after) == .changed else { return .stale }
                dispatches += 1
                if scenario == "targetChanged" { active = false }
                return .pasteSent
            }, usesKeyboardVerification: true, reviewOwnDraft: { active })
        var statuses = [DictationReviewStatus]()
        review.begin(
            id: "entry", original: sample, editor: editor, astra: { .init(edits: [sampleEdits[0]]) },
            autoReplace: { true }, status: { statuses.append($0) },
            didKeep: { _, _ in Issue.record("Posting a paste must not start learning") },
            didUndo: { Issue.record("No verified history was created") },
            didChange: { _, _ in Issue.record("Posting a paste cannot confirm a history update") })
        try await scene.wait { statuses.last == .uncertain }
        #expect(dispatches == 1 && scene.input.string != sample)
        if scenario != "targetChanged" {
            let strip = try #require(scene.strip)
            #expect(strip.accessibilityLabel() == "撤销修改")
            let undo = try #require(strip.buttons.first)
            #expect(undo.title == "撤销" && strip.buttons.count == 1)
            if scenario == "typing" { scene.onInput?() }
            undo.performClick(nil)
            try await scene.wait { scene.strip == nil }
        }
        #expect(scene.strip == nil && scene.onInput == nil)
        #expect(dispatches == (scenario == "undo" ? 2 : 1))
        #expect((scene.input.string == sample) == (scenario == "undo"))
        #expect(!statuses.contains(.applied) && !statuses.contains(.undone))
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
                }, confirmsDraft: { _ in true })
            review.begin(
                id: "A", original: sample, editor: editor, astra: { .init(edits: sampleEdits) },
                didKeep: { _, _ in Issue.record("Unverified text was learned") },
                didChange: { _, _ in Issue.record("Unverified history update") })
            try await scene.wait { scene.strip != nil }
            let button = try #require(scene.strip?.buttons.first)
            button.performClick(nil)
            button.performClick(nil)
            try await scene.wait { scene.strip == nil }
            #expect(writes == (copyOnly ? 0 : 1))
            #expect(probes == (copyOnly ? 2 : 1))
        }
    }

    @Test func keepingEveryWordDismissesWithoutChangingTheEditor() async throws {
        let scene = ReviewScene(text: sample)
        let review = DictationReviewController(surface: scene, copy: { _ in false })
        defer { review.dismiss() }
        review.begin(
            id: "A", original: sample, editor: scene.editor, astra: { .init(edits: sampleEdits) },
            didKeep: { _, _ in Issue.record("Skipped corrections were learned") },
            didChange: { _, _ in Issue.record("Unexpected history write") })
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
        let review = try #require(
            DictationCorrections(original: input, edits: [.init(original: "需球", replacement: "需求")]))
        scene.show(.review(review, copy: false), at: nil, clicked: { _ in }, dismissed: {})
        #expect(scene.strip?.buttons.count == 2)
        #expect(scene.strip?.buttons.first?.title == "替换")
        try scene.save("single")
    }

    @Test func overflowKeepsApprovalVisibleAndSupportsEnglish() throws {
        let scene = ReviewScene(text: sample)
        let batch = try #require(DictationCorrections(original: sample, edits: sampleEdits))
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
    var editor: DictationEditor { .local(input, start: 0) { _ in true } }
    private(set) var highlighted: Int?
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
        if onInput == nil, canMonitor { onInput = dismissed }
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
    func highlight(_ frames: [Int: CGRect], applied: Bool) {
        highlighted = frames.count
        overlay?.removeFromSuperview()
        overlay = nil
        if !applied { strip?.markUnlocatedWords(except: Set(frames.keys)) }
        guard !frames.isEmpty else { return }
        let rects = frames.mapValues { canvas.convert(window.convertFromScreen($0), from: nil) }
        let overlay = DictationWordHighlights(frame: canvas.bounds, words: rects, applied: applied)
        canvas.addSubview(overlay)
        self.overlay = overlay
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
