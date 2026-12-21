import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

final class SkydiveProgressTests: XCTestCase {
    private let click = SkydiveAction(
        target: "desktop_click", arguments: Data(#"{"ref_id":"@s1:e7"}"#.utf8))
    private let next = SkydiveAction(
        target: "desktop_click", arguments: Data(#"{"ref_id":"@s2:e8"}"#.utf8))
    private let snapshot = SkydiveAction(target: "desktop_snapshot")

    func testFailureNeedsANewMethodOrNewEvidenceEvenAsFramesChange() {
        var progress = SkydiveProgress()
        let scope = UUID()
        _ = progress.recordPreview(1, canReview: true)
        XCTAssertFalse(progress.repeatedFailure("desktop_click", on: scope))
        _ = progress.recordPreview(2, canReview: true)
        XCTAssertTrue(progress.repeatedFailure("desktop_click", on: scope))
        XCTAssertFalse(progress.repeatedFailure("desktop_press", on: scope))
        progress.recordLayout(998)
        XCTAssertFalse(progress.repeatedFailure("desktop_click", on: scope))
        progress.acceptedCorrection()
        XCTAssertFalse(progress.repeatedFailure("desktop_click", on: scope))
        XCTAssertFalse(progress.repeatedFailure("desktop_click", on: UUID()))
    }

    func testUncertainDeliveryAllowsConditionChecksButSleepCannotResolveIt() {
        let delay = SkydiveAction(target: "desktop_wait", arguments: Data(#"{"ms":3000}"#.utf8))
        let event = SkydiveAction(target: "desktop_wait", arguments: Data(#"{"text":"ready","timeout":3000}"#.utf8))
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(delay))
        _ = progress.record(click, result: .uncertain("No acknowledgement"), context: nil)
        XCTAssertNotNil(progress.refusal(delay))
        XCTAssertNil(progress.refusal(event))
        XCTAssertNil(progress.refusal(snapshot))
        _ = progress.record(event, result: .verified("Ready"), context: nil)
        XCTAssertNotNil(progress.refusal(click))
    }

    func testReviewUsesOnlyReceiptsForInputsThatRanInThisRequest() {
        var progress = SkydiveProgress()
        _ = progress.record(snapshot, result: .verified("Prior content"), context: nil)
        _ = progress.record(click, result: .blocked("Unavailable"), context: nil)
        _ = progress.record(.init(target: "desktop_batch"), result: .verified(#"{"status":"no_write"}"#), context: nil)
        XCTAssertTrue(progress.dispatched.isEmpty)
        _ = progress.record(click, result: .delivered("Effect unknown"), context: nil)
        _ = progress.record(.init(target: "desktop_type"), result: .verified("Private content"), context: nil)
        _ = progress.record(.init(target: "desktop_press"), result: .uncertain("Timeout"), context: nil)
        XCTAssertEqual(progress.dispatched, ["desktop_click", "desktop_type"])
    }

    func testRenamingAnUnverifiedKeyCannotResubmitIt() throws {
        func press(_ key: String, batch: Bool) throws -> SkydiveAction {
            let fields = ["combo": key, "window_id": "w-1"]
            if !batch {
                return .init(target: "desktop_press", arguments: try JSONEncoder().encode(fields))
            }
            let steps = try JSONSerialization.data(withJSONObject: [["command": "press", "args": fields]])
            let args = ["commands_json": String(decoding: steps, as: UTF8.self)]
            return .init(target: "desktop_batch", arguments: try JSONEncoder().encode(args))
        }
        for batch in [false, true] {
            var progress = SkydiveProgress()
            let first = try press("Enter", batch: batch)
            XCTAssertNil(progress.refusal(first))
            _ = progress.record(first, result: .delivered("Unverified"), context: nil)
            XCTAssertNotNil(try progress.refusal(press("RETURN", batch: batch)))
            XCTAssertNotNil(try progress.refusal(press("ENTER", batch: batch)))
            if !batch {
                XCTAssertNil(progress.refusal(click))
                _ = progress.record(click, result: .delivered("Unverified"), context: nil)
                XCTAssertNil(try progress.refusal(press("Return", batch: false)))
            }
        }
    }

    func testChangedViewOnlyRearmsTheMatchedNavigationKey() {
        for key in ["down", "enter"] {
            var progress = SkydiveProgress()
            let action = SkydiveAction(target: "desktop_press", arguments: Data(#"{"combo":"\#(key)"}"#.utf8))
            XCTAssertNil(progress.refusal(action))
            _ = progress.record(action, result: .delivered("Effect unknown"), context: nil)
            progress.changedControlView(after: "left")
            XCTAssertNotNil(progress.refusal(action))
            progress.changedControlView(after: key)
            XCTAssertEqual(progress.refusal(action) == nil, key == "down")
        }
    }

    func testChangedViewRearmsOnlyTheExactDeliveredShortcutInItsDelegation() throws {
        let mode = try XCTUnwrap(
            SkydiveControlSpace(
                data: Data(
                    #"{"mode":"motion","goal":"Inspect","evidence":"Visible shortcuts","tap_keys":["g","2"]}"#.utf8)))
        let tap = SkydiveAction(target: "desktop_press", arguments: Data(#"{"combo":"g"}"#.utf8))
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(tap))
        _ = progress.record(tap, result: .delivered("Dispatched"), context: nil)
        progress.changedControlView(after: "g")
        XCTAssertNotNil(progress.refusal(tap))
        progress.changedControlView(after: "2", in: mode)
        XCTAssertNotNil(progress.refusal(tap))
        progress.changedControlView(after: "g", in: mode)
        XCTAssertNil(progress.refusal(tap))
        _ = progress.record(tap, result: .uncertain("Lost receipt"), context: nil)
        progress.changedControlView(after: "g", in: mode)
        XCTAssertNotNil(progress.refusal(tap))
    }

    func testDelegatedShortcutCannotRearmUnlistedOrSeparatelyTargetedInput() throws {
        let mode = try XCTUnwrap(
            SkydiveControlSpace(
                data: Data(#"{"mode":"motion","goal":"Inspect","evidence":"Visible shortcut","tap_keys":["g"]}"#.utf8)))
        for (key, args) in [
            ("t", #"{"combo":"t"}"#), ("g", #"{"combo":"g","window_id":"w-7"}"#),
            ("cmd+g", #"{"combo":"cmd+g"}"#),
        ] {
            let action = SkydiveAction(target: "desktop_press", arguments: Data(args.utf8))
            var progress = SkydiveProgress()
            XCTAssertNil(progress.refusal(action))
            _ = progress.record(action, result: .delivered("Dispatched"), context: nil)
            progress.changedControlView(after: key, in: mode)
            XCTAssertNotNil(progress.refusal(action))
        }
    }

    func testOnlyTheLastDeliveredChordCanBeRearmedAfterAChangedView() {
        let action = SkydiveAction(
            target: SkydiveKeyHold.name, arguments: Data(#"{"keys":["left","down"],"duration_ms":120}"#.utf8))
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(action))
        _ = progress.record(action, result: .delivered("Keys released"), context: nil)
        for other in ["left", "left+up", "right+down"] {
            progress.changedControlView(after: other)
            XCTAssertNotNil(progress.refusal(action))
        }
        progress.changedControlView(after: "left+down")
        XCTAssertNil(progress.refusal(action))
        _ = progress.record(action, result: .uncertain("Lost connection"), context: nil)
        progress.changedControlView(after: "left+down")
        XCTAssertNotNil(progress.refusal(action))
    }

    func testUnsupportedMethodFollowsLocatedControlAcrossRefreshButNotTransientErrors() {
        let scope = SkydiveScreenContext(id: UUID(), app: "Fixture")
        for failure in ["TARGET_ACTION_UNSUPPORTED", "PROCESS_FOCUS", "STALE_REF"] {
            var progress = SkydiveProgress()
            _ = progress.record(snapshot, result: .verified("@s1:e7 button More [xy 110,190]"), context: scope)
            XCTAssertNil(progress.refusal(click, context: scope.id))
            _ = progress.record(click, result: .retryableObservation(failure + " unavailable"), context: scope)
            progress.rejectedBeforeDispatch()
            _ = progress.record(snapshot, result: .verified("@s2:e8 button More [xy 110,190]"), context: scope)
            if failure == "TARGET_ACTION_UNSUPPORTED" {
                XCTAssertNotNil(progress.refusal(next, context: scope.id))
                _ = progress.record(snapshot, result: .verified("@s2:e8 button More [xy 130,190]"), context: scope)
            }
            XCTAssertNil(progress.refusal(next, context: scope.id))
        }
    }

    func testKeyRefusalFollowsTheEditorAcrossClicksReadsAndEquivalentProposals() {
        let scope = SkydiveScreenContext(id: UUID(), app: "Editor")
        let key = SkydiveAction(target: "desktop_press", arguments: Data(#"{"app":"Editor","combo":"Return"}"#.utf8))
        let alias = SkydiveAction(
            target: "desktop_press", arguments: Data(#"{"window_id":"w-8","combo":"ENTER","timeout_ms":750}"#.utf8))
        let batch = SkydiveAction(
            target: "desktop_batch",
            arguments: Data(#"{"commands_json":"[{\"command\":\"press\",\"args\":{\"combo\":\"enter\"}}]"}"#.utf8))
        for reason in ["KEY_TARGET_CHANGED", "KEY_DISPATCH_BLOCKED", "PROCESS_FOCUS"] {
            var progress = SkydiveProgress()
            XCTAssertNil(progress.refusal(key, context: scope.id))
            _ = progress.record(
                key, result: .retryableObservation(reason + " No key sent."), context: scope, inputFocus: scope.id)
            progress.rejectedBeforeDispatch()
            XCTAssertNil(progress.refusal(click, context: scope.id))
            _ = progress.record(click, result: .delivered("Clicked"), context: scope)
            _ = progress.record(snapshot, result: .verified("Editor"), context: scope)
            for repeated in [alias, key, batch] { XCTAssertNotNil(progress.refusal(repeated, context: scope.id)) }
            var newFocus = progress
            XCTAssertNil(newFocus.refusal(key, context: UUID()))
            var corrected = progress
            corrected.acceptedCorrection()
            XCTAssertNil(corrected.refusal(key, context: scope.id))
            let edit = SkydiveAction(target: "desktop_type", arguments: Data(#"{"text":"updated"}"#.utf8))
            XCTAssertNil(progress.refusal(edit, context: scope.id))
            _ = progress.record(edit, result: .delivered("Typed"), context: scope)
            XCTAssertNil(progress.refusal(key, context: scope.id))
        }
    }

    func testLostFocusReceiptPermitsAnotherApproachOnlyAfterObservingTheWindow() {
        let scope = SkydiveScreenContext(id: UUID(), app: "Editor")
        let focus = SkydiveAction(target: "desktop_focus_window", arguments: Data(#"{"window_id":"w-42"}"#.utf8))
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(focus))
        _ = progress.record(focus, result: .uncertain("Timeout"), context: scope)
        XCTAssertTrue(progress.readOnly)
        _ = progress.record(snapshot, result: .blocked("No target"), context: scope)
        XCTAssertNotNil(progress.refusal(next))
        _ = progress.record(snapshot, result: .verified("@s2:e8 button Next"), context: scope)
        XCTAssertFalse(progress.readOnly)
        XCTAssertNotNil(progress.refusal(focus))
        XCTAssertNil(progress.refusal(next))
        _ = progress.record(next, result: .uncertain("No reply"), context: scope)
        _ = progress.record(snapshot, result: .verified("@s3:e8 button Next"), context: scope)
        XCTAssertTrue(progress.readOnly)
        XCTAssertNotNil(progress.refusal(click))
    }

    @MainActor
    func testNewForegroundCaptureReleasesOnlyLostActivationAndNeverRearmsIt() async {
        let scope = SkydiveScreenContext(id: UUID(), app: "Editor")
        let focus = SkydiveAction(target: "desktop_focus_window", arguments: Data(#"{"window_id":"w-42"}"#.utf8))
        let screenshot = SkydiveAction(target: "desktop_screenshot")
        let pointer = SkydiveAction(
            target: "desktop_mouse_click", arguments: Data(#"{"xy":"20,30","frame_id":"123456abcdef"}"#.utf8))
        let eye = SkydiveVision()
        let png = Data([137, 80, 78, 71, 13, 10, 26, 10])
        let old = eye.record(png, id: "123456789abc", surface: scope.id)
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(focus))
        _ = progress.record(focus, result: .uncertain("Timeout"), context: scope)
        _ = progress.record(screenshot, result: .verified(#"{"frame_id":"123456abcdef"}"#), context: scope)
        XCTAssertTrue(progress.readOnly)
        for frame in [
            old, eye.record(png, id: "123456abcdef", surface: UUID()),
            eye.record(png, id: nil, surface: scope.id),
            eye.record(png, id: "123456abcdef", surface: scope.id, evidenceOnly: true),
        ] {
            progress.observedWorkspace(frame, on: scope.id)
            XCTAssertNotNil(progress.refusal(pointer))
        }
        let fresh = eye.record(png, id: "123456abcdef", surface: scope.id)
        progress.observedWorkspace(fresh, on: scope.id)
        XCTAssertFalse(progress.readOnly)
        XCTAssertNotNil(progress.refusal(focus))
        XCTAssertNil(progress.refusal(pointer))

        for name in ["desktop_type", "desktop_press", "desktop_drag", "desktop_mouse_click"] {
            var write = SkydiveProgress()
            _ = write.record(.init(target: name), result: .uncertain("Timeout"), context: scope)
            write.observedWorkspace(eye.record(png, id: "fedcba654321", surface: scope.id), on: scope.id)
            XCTAssertTrue(write.readOnly, name)
            XCTAssertNotNil(write.refusal(pointer), name)
        }
    }

    func testInterceptedClickRequiresFreshEvidenceAndDoesNotEndTheTask() {
        var progress = SkydiveProgress()
        let scope = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
        let refusal = SkydiveOutcome.retryableObservation("TARGET_OCCLUDED Another control covers the target.")
        _ = progress.record(snapshot, result: .verified("@s1:e7 button Expand"), context: scope)
        XCTAssertNil(progress.refusal(click, context: scope.id))
        XCTAssertTrue(progress.evidence.needsControlRead(click, result: refusal, on: scope.id))
        _ = progress.record(click, result: refusal, context: scope)
        XCTAssertFalse(progress.readOnly)
        XCTAssertTrue(progress.evidence.references(on: scope.id).isEmpty)
        XCTAssertNotNil(progress.refusal(next, context: scope.id))
        _ = progress.record(snapshot, result: .verified("@s2:e8 button Next"), context: scope)
        XCTAssertNil(progress.refusal(next, context: scope.id))
        _ = progress.record(next, result: .uncertain("TARGET_OCCLUDED"), context: scope)
        _ = progress.record(snapshot, result: .verified("@s1:e7 button Expand"), context: scope)
        XCTAssertTrue(progress.readOnly)
        XCTAssertNotNil(progress.refusal(click, context: scope.id))
    }

    func testInlineFeedbackUsesOnlyCurrentControlsAndSkipsExistingChecks() throws {
        var evidence = SkydiveEvidence()
        let scope = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
        _ = evidence.record(snapshot, result: .verified("@s1:e7 button Expand"), context: scope)
        let dispatched = SkydiveOutcome.delivered("Input dispatched")
        XCTAssertTrue(evidence.needsControlRead(click, result: dispatched, on: scope.id))
        XCTAssertFalse(evidence.needsControlRead(click, result: dispatched, on: UUID()))
        XCTAssertFalse(evidence.needsControlRead(next, result: dispatched, on: scope.id))
        XCTAssertFalse(evidence.needsControlRead(click, result: .uncertain("Lost reply"), on: scope.id))
        XCTAssertFalse(evidence.needsControlRead(click, result: .verified("Checked"), on: scope.id))
        for last in ["click", "snapshot", "find", "wait"] {
            let step = #"{"command":"click","args":{"ref_id":"@s1:e7"}}"#
            let wire = last == "click" ? "[\(step)]" : #"[\#(step),{"command":"\#(last)"}]"#
            let batch = SkydiveAction(
                target: "desktop_batch", arguments: try JSONEncoder().encode(["commands_json": wire]))
            XCTAssertEqual(evidence.needsControlRead(batch, result: dispatched, on: scope.id), last == "click")
            let stale = SkydiveOutcome.retryableObservation("STALE_REF Read the window again.")
            XCTAssertTrue(evidence.needsControlRead(batch, result: stale, on: scope.id))
            XCTAssertFalse(evidence.needsControlRead(batch, result: stale, on: UUID()))
            XCTAssertFalse(
                evidence.needsControlRead(batch, result: .retryableObservation("Invalid steps"), on: scope.id))
        }
    }

    func testStoppedBatchUsesTheActualRefusalInsteadOfItsPlannedFinalRead() throws {
        let scope = SkydiveScreenContext(id: UUID(), app: "Sample", focus: "group")
        let wire = #"[{"command":"click","args":{"ref_id":"@s1:e7"}},{"command":"snapshot"}]"#
        let batch = SkydiveAction(target: "desktop_batch", arguments: try JSONEncoder().encode(["commands_json": wire]))
        var progress = SkydiveProgress()
        _ = progress.record(snapshot, result: .verified("@s1:e7 button Expand"), context: scope)
        let failed = SkydiveOutcome.retryableObservation(#"{"status":"failed","refused_control_index":0}"#)
        XCTAssertTrue(progress.evidence.needsControlRead(batch, result: failed, on: scope.id))
        XCTAssertFalse(progress.evidence.needsControlRead(batch, result: failed, on: UUID()))
        for receipt in [
            SkydiveOutcome.delivered(#"{"status":"partial"}"#),
            .delivered(#"{"status":"partial","refused_control_index":1}"#),
            .delivered(#"{"status":"partial","refused_control_index":0,"controls":"@s2:e8 button Next"}"#),
            .uncertain(#"{"status":"partial","refused_control_index":0}"#),
        ] {
            XCTAssertFalse(progress.evidence.needsControlRead(batch, result: receipt, on: scope.id))
        }
        let partial = SkydiveOutcome.delivered(#"{"status":"partial","refused_control_index":0}"#)
        XCTAssertTrue(progress.evidence.needsControlRead(batch, result: partial, on: scope.id))
        XCTAssertNil(progress.refusal(batch))
        _ = progress.record(batch, result: partial, context: scope)
        XCTAssertTrue(progress.needsObservation)
        _ = progress.record(snapshot, result: .verified("@s2:e8 button Next"), context: scope)
        XCTAssertFalse(progress.needsObservation)
        XCTAssertTrue(progress.needsResultCheck)
        XCTAssertNotNil(progress.refusal(batch))
        XCTAssertNil(progress.refusal(next))
    }

    func testRefreshingReferencesCannotReplayAPartialOrReconciledInsertion() throws {
        let focus = SkydiveScreenContext(id: UUID(), app: "Fixture", focus: "text_field")
        let first = SkydiveAction(target: "desktop_type", arguments: Data(#"{"ref_id":"@old:e1","text":"abc"}"#.utf8))
        let fresh = SkydiveAction(target: "desktop_type", arguments: Data(#"{"ref_id":"@new:e8","text":"abc"}"#.utf8))
        let steps = #"[{"command":"type","args":{"ref_id":"@new:e8","text":"abc"}}]"#
        let batch = SkydiveAction(
            target: "desktop_batch", arguments: try JSONEncoder().encode(["commands_json": steps]))
        for receipt in [SkydiveOutcome.partialInput(confirmed: 1, requested: 3), .uncertain("No receipt")] {
            var progress = SkydiveProgress()
            XCTAssertNil(progress.refusal(first, context: focus.id))
            _ = progress.record(first, result: receipt, context: focus)
            _ = progress.record(snapshot, result: .verified("@new:e8 textfield"), context: focus)
            XCTAssertTrue(progress.needsResultCheck)
            if progress.readOnly {
                _ = progress.record(snapshot, result: .inputObserved("@new:e8 textfield"), context: focus)
                XCTAssertFalse(progress.needsResultCheck)
            }
            XCTAssertNotNil(progress.refusal(fresh, context: focus.id))
            XCTAssertNotNil(progress.refusal(batch, context: focus.id))
            XCTAssertNil(progress.refusal(fresh, context: UUID()))
        }
    }

    func testReleasedGestureRequiresBoundReadAndRejectsRepackedStartedPaths() throws {
        let focus = SkydiveScreenContext(id: UUID(), app: "Fixture", focus: "group")
        let bound = SkydiveAction(target: "desktop_snapshot", focusID: focus.id)
        func drag(_ indices: [Int], duration: Int = 30) throws -> SkydiveAction {
            let arguments = try JSONSerialization.data(
                withJSONObject: [
                    "paths": indices.map { [[$0, 5], [$0, 10]] }, "duration": duration,
                ] as [String: Any])
            return .init(target: "desktop_drag", arguments: arguments)
        }
        let all = try drag([1, 2, 3])
        let partial = SkydiveOutcome.partialGesture(completed: 1, started: 2, total: 3)
        for result in [partial, .uncertain("Transport failed"), .partialGesture(completed: 1, started: 3, total: 3)] {
            var progress = SkydiveProgress()
            XCTAssertNil(progress.refusal(all, context: focus.id))
            _ = progress.record(all, result: result, context: focus, inputFocus: focus.id)
            _ = progress.record(snapshot, result: .verified("Window"), context: focus)
            _ = progress.record(bound, result: .verified("Window"), context: .init(id: UUID(), app: "Fixture"))
            _ = progress.record(bound, result: .verified(""), context: focus)
            XCTAssertNotNil(try progress.refusal(drag([3]), context: focus.id))
            _ = progress.record(bound, result: .verified("@new:e1 group"), context: focus)
            XCTAssertTrue(progress.needsResultCheck || progress.readOnly)
            XCTAssertNotNil(try progress.refusal(drag([1, 2, 3], duration: 90), context: focus.id))
            XCTAssertNotNil(try progress.refusal(drag([2]), context: focus.id))
            XCTAssertEqual(try progress.refusal(drag([3]), context: focus.id) == nil, result == partial)
        }
    }

    func testInterruptedPointerBatchRequiresBoundReadAndProtectsOnlyStartedSteps() throws {
        let focus = SkydiveScreenContext(id: UUID(), app: "Fixture", focus: "group")
        let check = SkydiveAction(target: "desktop_snapshot", focusID: focus.id)
        func batch(_ prefix: String) throws -> SkydiveAction {
            let commands = """
                [\(prefix),{"command":"drag","args":{"from_xy":"2,5","to_xy":"2,10"}},
                {"command":"drag","args":{"from_xy":"3,5","to_xy":"3,10"}}]
                """
            return SkydiveAction(
                target: "desktop_batch", arguments: try JSONEncoder().encode(["commands_json": commands]))
        }
        let all = try batch(#"{"command":"mouse-click","args":{"xy":"1,5"}}"#)
        let partial = SkydiveOutcome.interruptedBatch(completed: 1, total: 3)
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(all, context: focus.id))
        progress.acceptedCorrection()
        _ = progress.record(all, result: partial, context: focus, inputFocus: focus.id)
        XCTAssertTrue(progress.needsGestureCheck)
        _ = progress.record(snapshot, result: .verified("Window"), context: focus)
        _ = progress.record(check, result: .verified("Window"), context: .init(id: UUID(), app: "Fixture"))
        _ = progress.record(check, result: .verified(""), context: focus)
        XCTAssertTrue(progress.readOnly)
        _ = progress.record(check, result: .verified("@s:e1 group Updated"), context: focus)
        XCTAssertFalse(progress.readOnly)
        let click = SkydiveAction(target: "desktop_mouse_click", arguments: Data(#"{"xy":"1.0,5"}"#.utf8))
        let replay = SkydiveAction(target: "desktop_drag", arguments: Data(#"{"paths":[[[2,5],[2,10]]]}"#.utf8))
        let other = SkydiveAction(target: "desktop_drag", arguments: Data(#"{"from_xy":"3,5","to_xy":"3,10"}"#.utf8))
        XCTAssertNotNil(progress.refusal(click, context: focus.id))
        XCTAssertNotNil(progress.refusal(replay, context: focus.id))
        let regrouped = try batch(#"{"command":"mouse-move","args":{"xy":"4,5"}}"#)
        XCTAssertNotNil(progress.refusal(regrouped, context: focus.id))
        XCTAssertNil(progress.refusal(other, context: focus.id))

        let risky = try batch(#"{"command":"press","args":{"combo":"return"}}"#)
        for (action, receipt, scope) in [
            (risky, partial, focus.id), (all, partial, UUID()), (all, .uncertain("Transport timeout"), focus.id),
            (all, .interruptedBatch(completed: 0, total: 3), focus.id),
            (all, .interruptedBatch(completed: 1, total: 4), focus.id),
        ] {
            var locked = SkydiveProgress()
            _ = locked.record(action, result: receipt, context: focus, inputFocus: scope)
            XCTAssertFalse(locked.needsGestureCheck)
            _ = locked.record(check, result: .verified("@s:e1 group Updated"), context: focus)
            XCTAssertTrue(locked.readOnly)
        }
    }

    func testStoppedBatchProtectsDeliveredStepsWithoutSuppressingARefusedStep() throws {
        let commands = """
            [{"command":"mouse-click","args":{"xy":"1,5"}},{"command":"mouse-click","args":{"xy":"2,5"}}]
            """
        let batch = SkydiveAction(
            target: "desktop_batch", arguments: try JSONEncoder().encode(["commands_json": commands]))
        let first = SkydiveAction(target: "desktop_mouse_click", arguments: Data(#"{"xy":"1,5"}"#.utf8))
        let second = SkydiveAction(target: "desktop_mouse_click", arguments: Data(#"{"xy":"2,5"}"#.utf8))
        let receipt = """
            {"status":"partial","completed":2,"total":2,"results":[
            [0,"mouse-click","delivered_unverified"],[1,"mouse-click","not_delivered","INPUT_BLOCKED"]]}
            """
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(batch))
        _ = progress.record(batch, result: .delivered(receipt), context: nil)
        XCTAssertNotNil(progress.refusal(second))
        _ = progress.record(snapshot, result: .verified("@s:e1 group Updated"), context: nil)
        XCTAssertNotNil(progress.refusal(first))
        XCTAssertNil(progress.refusal(second))
    }

    func testOnlyAnAttestedSnapshotAtTheOriginalFocusCanResolveUncertainTyping() {
        let type = SkydiveAction(target: "desktop_type", arguments: Data(#"{"ref_id":"@old:e3","text":"abc"}"#.utf8))
        let original = SkydiveScreenContext(id: UUID(), app: "Fixture", focus: "text_field")
        let other = SkydiveScreenContext(id: UUID(), app: "Fixture", focus: "text_field")
        let label = "@new:e1 textfield [value matches last input]"
        for action in [type, click, SkydiveAction(target: "desktop_batch")] {
            var progress = SkydiveProgress()
            XCTAssertNil(progress.refusal(action))
            _ = progress.record(action, result: .uncertain("Timeout"), context: original)
            _ = progress.record(snapshot, result: .verified(label), context: original)
            XCTAssertNotNil(progress.refusal(next))
            _ = progress.record(snapshot, result: .inputObserved(label), context: other)
            XCTAssertNotNil(progress.refusal(next))
            _ = progress.record(.init(target: "desktop_find"), result: .inputObserved(label), context: original)
            XCTAssertNotNil(progress.refusal(next))
            _ = progress.record(snapshot, result: .inputObserved(label), context: original)
            XCTAssertNotNil(progress.refusal(action))
            XCTAssertEqual(progress.refusal(next) == nil, action == type)
        }
    }

    func testReconsiderationRequiresFreshEvidenceToRepeatAndCannotRestoreWriteAccess() {
        var progress = SkydiveProgress()
        XCTAssertEqual(progress.nextStage(since: 0), .changeApproach)
        XCTAssertNil(progress.nextStage(since: 0))
        progress.rejectedProposal("desktop_click")
        XCTAssertEqual(progress.nextStage(since: 0), .advance)
        progress.rejectedProposal("desktop_click")
        XCTAssertEqual(progress.nextStage(since: 1), .changeApproach)
        XCTAssertNil(progress.nextStage(since: 1))
        progress.acceptedCorrection()
        XCTAssertEqual(progress.nextStage(since: 1), .advance)
        _ = progress.record(click, result: .uncertain("No acknowledgement"), context: nil)
        progress.recordNative(123)
        XCTAssertNil(progress.nextStage(since: 1))
    }

    func testChangingOnlyReferenceIDsDoesNotCreateProgressOrModifyReplayProtection() throws {
        for batch in [false, true] {
            var progress = SkydiveProgress()
            for (n, name) in ["First", "First", "Second"].enumerated() {
                let ref = "@s\(n):e8"
                _ = progress.record(snapshot, result: .verified("\(ref) row \(name)"), context: nil)
                let arguments =
                    batch
                    ? ["commands_json": #"[{"command":"click","args":{"ref_id":"\#(ref)","timeout_ms":\#(n)}}]"#]
                    : ["ref_id": ref]
                let action = SkydiveAction(
                    target: batch ? "desktop_batch" : "desktop_click",
                    arguments: try JSONEncoder().encode(arguments))
                XCTAssertNil(progress.refusal(action))
                _ = progress.record(action, result: .verified("ok"), context: nil)
                XCTAssertEqual(progress.receiptCount, n < 2 ? 2 : 4)
                XCTAssertNotNil(progress.refusal(action))
            }
        }
    }

    func testMovingTargetNeverClearsPreviousDeliveryOnPreflightOrSuccess() {
        var progress = SkydiveProgress()
        let tap = SkydiveAction(target: "desktop_mouse_click", arguments: Data(#"{"xy":"60,90"}"#.utf8))
        XCTAssertNil(progress.refusal(tap))
        _ = progress.record(tap, result: .delivered("ok"), context: nil)
        XCTAssertNil(progress.refusal(tap, movedTarget: true))
        progress.rejectedBeforeDispatch()
        XCTAssertNotNil(progress.refusal(tap))
        XCTAssertNil(progress.refusal(tap, movedTarget: true))
        _ = progress.record(tap, result: .delivered("ok"), context: nil)
        XCTAssertNotNil(progress.refusal(tap))
    }

    func testGestureCanRecurAfterAnInterveningInputButNotAfterAReadOrRejectedProposal() {
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(click))
        _ = progress.record(click, result: .delivered("ok"), context: nil)
        _ = progress.record(snapshot, result: .verified("controls"), context: nil)
        XCTAssertNotNil(progress.refusal(click))
        XCTAssertNil(progress.refusal(next))
        progress.rejectedBeforeDispatch()
        XCTAssertNotNil(progress.refusal(click))
        XCTAssertNil(progress.refusal(next))
        _ = progress.record(next, result: .verified("ok"), context: nil)
        XCTAssertNil(progress.refusal(click))
    }

    func testObservationBatchCanVerifyButCannotSubstituteForAnActionOrRearmARepeatedClick() {
        var progress = SkydiveProgress()
        let batch = SkydiveAction(target: "desktop_batch", arguments: Data("{}".utf8))
        let observation = #"{"status":"no_write","controls":"@s1:e8 row Draft [selected]"}"#
        XCTAssertNil(progress.refusal(batch))
        _ = progress.record(batch, result: .verified(observation), context: nil)
        XCTAssertFalse(progress.acted)
        XCTAssertTrue(progress.evidence.summary.contains("No action executed"))
        XCTAssertTrue(progress.evidence.summary.contains("Draft"))
        XCTAssertNil(progress.refusal(click))
        _ = progress.record(click, result: .delivered("ok"), context: nil)
        XCTAssertTrue(progress.needsResultCheck)
        XCTAssertNil(progress.refusal(batch))
        _ = progress.record(batch, result: .verified(#"{"status":"no_write"}"#), context: nil)
        XCTAssertTrue(progress.needsResultCheck)
        XCTAssertNil(progress.refusal(batch))
        _ = progress.record(batch, result: .verified(observation), context: nil)
        XCTAssertFalse(progress.needsResultCheck)
        XCTAssertNotNil(progress.refusal(click))
    }

    func testRepeatedTransitionsAreEvidenceOnlyAndExpireOnCorrection() {
        var progress = SkydiveProgress()
        for view in [1, 2, 2, 1] {
            _ = progress.recordPreview(view, canReview: true)
            XCTAssertFalse(progress.repeatedTransition)
        }
        _ = progress.recordPreview(2, canReview: false)
        XCTAssertFalse(progress.repeatedTransition)
        _ = progress.recordPreview(2, canReview: true)
        XCTAssertTrue(progress.repeatedTransition)
        XCTAssertNil(progress.refusal(click))
        progress.acceptedCorrection()
        XCTAssertFalse(progress.repeatedTransition)
    }

    func testAFrameFromAnOngoingActionCannotCompleteItOrCountAsNewState() {
        var progress = SkydiveProgress()
        XCTAssertFalse(progress.recordPreview(1, canReview: true))
        XCTAssertNil(progress.refusal(click))
        _ = progress.record(click, result: .delivered("ok"), context: nil)
        let count = progress.receiptCount
        XCTAssertFalse(progress.recordPreview(2, canReview: false))
        XCTAssertTrue(progress.needsResultCheck)
        XCTAssertTrue(progress.recordPreview(1, canReview: true))
        XCTAssertFalse(progress.needsResultCheck)
        XCTAssertEqual(progress.receiptCount, count)
        XCTAssertFalse(progress.recordPreview(3, canReview: true))
        XCTAssertEqual(progress.receiptCount, count)
        progress.recordLayout(42)
        progress.recordLayout(42)
        XCTAssertEqual(progress.receiptCount, count + 1)
        progress.recordLayout(43)
        XCTAssertEqual(progress.receiptCount, count + 2)
    }

    func testCompletedPreviewCanRevealAPartialBatchWithoutProvingCompletionOrReplayingIt() {
        var progress = SkydiveProgress()
        let batch = SkydiveAction(target: "desktop_batch")
        let scope = SkydiveScreenContext(id: UUID(), app: "Demo", focus: "group")
        XCTAssertNil(progress.refusal(batch))
        _ = progress.record(batch, result: .delivered(#"{"status":"partial"}"#), context: scope, inputFocus: scope.id)
        _ = progress.recordPreview(1, canReview: false)
        XCTAssertNotNil(progress.refusal(click))
        _ = progress.recordPreview(2, canReview: true)
        XCTAssertNil(progress.takeInspectionFocus())
        XCTAssertTrue(progress.needsResultCheck)
        XCTAssertNotNil(progress.refusal(batch))
        XCTAssertNil(progress.refusal(click))
    }

    func testInspectionRequiresTheOriginalFocusAndNoInterveningNativeTool() {
        var progress = SkydiveProgress()
        let scope = SkydiveScreenContext(id: UUID(), app: "Demo", focus: "group")
        _ = progress.record(click, result: .delivered("ok"), context: scope, inputFocus: UUID())
        XCTAssertNil(progress.takeInspectionFocus())
        _ = progress.record(click, result: .delivered("ok"), context: scope, inputFocus: scope.id)
        progress.recordNative(nil)
        XCTAssertNil(progress.takeInspectionFocus())
        _ = progress.record(click, result: .delivered("ok"), context: scope, inputFocus: scope.id)
        XCTAssertEqual(progress.takeInspectionFocus(), scope.id)
        XCTAssertNil(progress.takeInspectionFocus())
    }

    func testDistinctInputsCanFollowKnownDeliveryButNotAnIncompleteBatch() {
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(click))
        _ = progress.record(click, result: .delivered("Dispatched"), context: nil)
        XCTAssertNotNil(progress.refusal(click))
        XCTAssertNil(progress.refusal(next))
        let batch = SkydiveAction(target: "desktop_batch")
        _ = progress.record(batch, result: .delivered(#"{"status":"partial"}"#), context: nil)
        XCTAssertNotNil(progress.refusal(.init(target: "desktop_mouse_move")))
        _ = progress.record(snapshot, result: .verified("Fresh controls"), context: nil)
        XCTAssertTrue(progress.needsResultCheck)
        XCTAssertFalse(progress.needsObservation)
        XCTAssertTrue(progress.prompt(for: .advance).contains("only partly ran"))
        XCTAssertFalse(progress.needsResultCheck)
        XCTAssertNil(progress.refusal(.init(target: "desktop_mouse_move")))
    }

    func testPartialFocusRequiresUsefulObservationAndNeverAuthorizesReplay() {
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(click))
        _ = progress.record(click, result: .focusOnly("Focus verification timed out"), context: nil)
        XCTAssertNotNil(progress.refusal(next))

        let unrelated = SkydiveAction(target: "desktop_version")
        XCTAssertNil(progress.refusal(unrelated))
        _ = progress.record(unrelated, result: .verified("1.0"), context: nil)
        XCTAssertNotNil(progress.refusal(next))
        let lookup = SkydiveAction(target: "desktop_find")
        XCTAssertNil(progress.refusal(lookup))
        _ = progress.record(lookup, result: .retryableObservation("No match"), context: nil)
        XCTAssertNotNil(progress.refusal(next))

        XCTAssertNil(progress.refusal(snapshot))
        _ = progress.record(snapshot, result: .verified("@s2:e8 button Details"), context: nil)
        let sameClick = SkydiveAction(
            target: "desktop_click", arguments: Data(#"{"timeout_ms":250,"ref_id":"@s1:e7"}"#.utf8))
        XCTAssertNotNil(progress.refusal(sameClick))
        XCTAssertNil(progress.refusal(next))
        XCTAssertEqual(progress.names, ["desktop_click", "desktop_version", "desktop_find", "desktop_snapshot"])
    }

    func testInputGeometryIsBoundToTheObservedWindowAndNeverBecomesATargetForFollowUp() {
        var evidence = SkydiveEvidence()
        let context = SkydiveScreenContext(id: UUID(), app: "Sample")
        let drag = SkydiveAction(
            target: "desktop_drag",
            arguments: Data(#"{"from_xy":"-8,17","to_xy":"31, 28","text":"private"}"#.utf8))
        _ = evidence.record(drag, result: .delivered("Dispatched"), context: context)
        let state = evidence.record(snapshot, result: .verified("Current"), context: context)
        XCTAssertTrue(state.contains("screen (-8,17) to (31,28)"))
        XCTAssertFalse(state.contains("private"))
        XCTAssertFalse(evidence.summary.contains("-8,17"))
        let changed = evidence.record(snapshot, result: .verified("Another"), context: .init(id: UUID(), app: "Sample"))
        XCTAssertFalse(changed.contains("-8,17"))
    }

    func testReceiptDistinguishesImagePixelsFromScreenPoints() {
        var evidence = SkydiveEvidence()
        var click = SkydiveAction(
            target: "desktop_mouse_click", arguments: Data(#"{"xy":"84,97"}"#.utf8))
        click.frameID = "11335577aaee"
        let state = evidence.record(click, result: .delivered("Dispatched"), context: nil)
        XCTAssertTrue(state.contains("previous image pixels (84,97)"))
        XCTAssertFalse(state.contains("screen (84,97)"))
        XCTAssertFalse(state.contains("11335577aaee"))
    }

    func testReadOnlyVerificationSurvivesNewEvidence() {
        var progress = SkydiveProgress()
        XCTAssertNil(progress.refusal(click))
        _ = progress.record(click, result: .uncertain("Lost acknowledgement"), context: nil)
        XCTAssertTrue(progress.readOnly)
        XCTAssertNil(progress.refusal(snapshot))
        _ = progress.record(snapshot, result: .verified("@s2:e8 button Details"), context: nil)
        XCTAssertNotNil(progress.refusal(next))
        XCTAssertNil(progress.refusal(.init(target: "desktop_screenshot")))
        let save = SkydiveAction(
            target: "desktop_screenshot", arguments: Data(#"{"output_path":"/tmp/sample.png"}"#.utf8))
        XCTAssertNotNil(progress.refusal(save))
        XCTAssertTrue(progress.evidence.summary.contains("delivery uncertain"))
    }

    func testLayoutSurvivesFocusChangesButNeverAuthorizesInput() {
        var progress = SkydiveProgress()
        func observe(_ id: Int, _ x: Int = 100, window: Int = 1) -> Bool {
            let focus = id.isMultiple(of: 2) ? "[focused]" : ""
            let rows = [
                "@s\(id):e1 button A [xy 10,20]", "@s\(id):e2 button B \(focus) [xy \(x),10]",
            ]
            let page =
                "Window w-\(window) Board\n"
                + (id.isMultiple(of: 2) ? Array(rows.reversed()) : rows).joined(separator: "\n")
            let view = SkydiveScreenContext(id: UUID(), app: "Demo")
            return progress.record(snapshot, result: .verified(page), context: view).contains("same control layout")
        }
        XCTAssertFalse(observe(1))
        _ = progress.record(click, result: .retryableObservation("No input"), context: nil)
        _ = progress.record(next, result: .verified("Pressed"), context: nil)
        XCTAssertFalse(observe(2))
        _ = progress.record(click, result: .delivered("Posted"), context: nil)
        XCTAssertTrue(observe(3))
        XCTAssertFalse(observe(4, 120))
        _ = progress.record(click, result: .delivered("Posted"), context: nil)
        _ = progress.record(next, result: .verified("Pressed"), context: nil)
        XCTAssertFalse(observe(5, 120, window: 2))
        _ = progress.record(click, result: .uncertain("Lost acknowledgement"), context: nil)
        XCTAssertFalse(observe(6, 120, window: 2))
        XCTAssertTrue(progress.readOnly)
    }

    func testSnapshotChangesCompareLabelsWithinOneSurfaceAndExpireOldTargets() {
        var evidence = SkydiveEvidence()
        let original = SkydiveScreenContext(id: UUID(), app: "Demo")
        let other = SkydiveScreenContext(id: UUID(), app: "Demo")
        _ = evidence.record(snapshot, result: .verified("@s1:e7 row Sample"), context: original)
        let unchanged = evidence.record(snapshot, result: .verified("@s2:e4 row Sample"), context: original)
        XCTAssertTrue(unchanged.contains("Same visible controls"))
        let changed = evidence.record(
            snapshot, result: .verified("@s3:e4 row Sample\n@s3:e5 row Draft [selected]"), context: original)
        XCTAssertTrue(changed.contains("Newly visible: row Draft"))
        XCTAssertTrue(evidence.summary.contains("Draft"))
        let fresh = evidence.record(snapshot, result: .verified("@s4:e1 row Other"), context: other)
        XCTAssertFalse(fresh.contains("Newly visible"))
        XCTAssertFalse(evidence.summary.contains("Draft"))
        XCTAssertFalse(fresh.contains("Draft") || fresh.contains("@s3:"))
    }

    func testNativeHistoryKeepsBatchSelectionWithoutDuplicatingTheControlTree() {
        var evidence = SkydiveEvidence()
        let batch = SkydiveAction(target: "desktop_batch")
        let report =
            #"{"completed":2,"total":2,"failed":0,"status":"dispatched","controls":"@s2:e8 row June [selected]\n@s2:e9 button Details"}"#
        _ = evidence.record(batch, result: .delivered(report), context: nil)
        XCTAssertTrue(evidence.summary.contains("Observed selection: row June"))
        XCTAssertFalse(evidence.summary.contains("@s2") || evidence.summary.contains("Details"))
        let update = evidence.record(next, result: .verified("OK"), context: nil)
        XCTAssertTrue(update.contains("row June"))
        XCTAssertFalse(update.contains("desktop_batch"))
        XCTAssertTrue(evidence.summary.contains("desktop_batch"))
    }

    func testWorkRemainsAvailableForThreeMinutesWithoutExtendingQuestionWindow() {
        let then = ContinuousClock.Instant.now - .seconds(60)
        var dialogue = SkydiveDialogue()
        dialogue.remember(
            "Inspect the document", reply: "Which section?", app: "Demo", tools: ["desktop_snapshot"],
            outcome: "Selected introduction", now: then)
        XCTAssertFalse(dialogue.hasContext)
        XCTAssertTrue(dialogue.prompt("Continue", now: then + .seconds(179)).contains("Selected introduction"))
        XCTAssertEqual(dialogue.prompt("Continue", now: then + .seconds(180)), "Continue")
        let later = then + .seconds(181)
        dialogue.remember("Check details", reply: "Which item?", app: "Demo", now: later)
        XCTAssertFalse(dialogue.prompt("Next", now: later).contains("Selected introduction"))
        XCTAssertEqual(dialogue.prompt("Next", now: later + .seconds(45)), "Next")
    }

    func testScreenshotEvidenceIsByteBoundedAndCannotBeReplacedInTransit() {
        var transfer = SkydiveScreenshotTransfer()
        let bytes = Data(repeating: 0, count: SkydiveRequest.screenshotChunkBytes)
        let total = bytes.count + 1
        let limit = String(repeating: "é", count: 4096)
        XCTAssertEqual(transfer.append(bytes, offset: 0, total: total, evidence: limit + "x"), .invalid)
        XCTAssertNil(transfer.evidence)
        XCTAssertEqual(transfer.append(bytes, offset: 0, total: total, evidence: limit), .incomplete)
        let tail = Data([1])
        XCTAssertEqual(transfer.append(tail, offset: bytes.count, total: total, evidence: "changed"), .invalid)
        XCTAssertEqual(transfer.append(tail, offset: bytes.count, total: total), .complete(bytes + tail))
        XCTAssertEqual(transfer.evidence, limit)
    }
}
