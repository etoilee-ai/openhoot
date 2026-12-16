import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import OpenHootDesktop

@Suite
struct ComputerUseInterruptionTests {
    private let target = ElementTarget(
        element: AppElement(ref: "e1", kind: "button", label: "Save"), pid: 42,
        center: CGPoint(x: 50, y: 10), secure: false, actions: [])

    @Test func postedClicksAndPointerMovesDoNotInterruptTheBatch() throws {
        let before = ActInput { _, _ in 0 }
        let after = ActInput { state, type in
            state == .combinedSessionState && [.leftMouseDown, .leftMouseUp, .mouseMoved].contains(type) ? 1 : 0
        }
        try before.check(current: after)
    }

    @Test func aPreparationTicketOnlyAllowsInspectionAndItsExactDraft() throws {
        let c = ComputerUseControl()
        let ordinary = try c.ticket()
        #expect(c.hold(true))
        #expect(throws: ActInterruption.guidance) { try c.ticket(preview: true) }
        let nextSample = c.sampleTicket
        #expect(c.hold(true, preparing: 13))
        let preview = try c.ticket(preview: true)
        #expect(try c.ticket(draft: 13) == preview)
        #expect(throws: ActInterruption.guidance) { try c.ticket() }
        #expect(throws: ActInterruption.guidance) { try c.ticket(draft: 12) }
        #expect(throws: ActInterruption.guidance) { try c.check(ordinary, preview: true) }
        #expect(c.hold(true, preparing: 14))
        #expect(throws: ActInterruption.guidance) { try c.check(preview, preview: true) }
        #expect(c.sampleTicket == nextSample)
        #expect(c.hold(false))
        #expect(throws: ActInterruption.guidance) { try c.check(preview) }
        #expect(throws: ActInterruption.guidance) { try c.ticket(draft: 14) }
        #expect(try c.ticket() == nextSample)
    }

    @Test func newVoiceInputFencesOldWorkEvenWhenTheCorrectionIsAlreadyOver() throws {
        let control = ComputerUseControl()
        let initial = try control.ticket()
        #expect(!control.hold(false))
        try control.check(initial)
        #expect(control.hold(true))
        #expect(throws: ActInterruption.guidance) { try control.check(initial) }
        #expect(throws: ActInterruption.guidance) { try control.ticket() }
        #expect(control.hold(false))
        #expect(throws: ActInterruption.guidance) { try control.check(initial) }
        let next = try control.ticket()
        control.invalidate()
        #expect(throws: ActInterruption.guidance) { try control.check(next) }
    }

    @Test func clickPreviewTracksTheActualCenterEvenForLargeCanvases() throws {
        var canvas = target
        canvas.frame = CGRect(x: 0, y: 0, width: 900, height: 500)
        canvas.center = CGPoint(x: 450, y: 250)
        let click = try #require(canvas.pointerFrame(for: "press"))
        #expect(click.midX == 450 && click.midY == 250)
        canvas.actions = ["AXPress"]
        #expect(canvas.pointerFrame(for: "press") == canvas.frame)
    }

    @Test func physicalInputSinceTheFirstStepInvalidatesTheRest() {
        let before = ActInput { _, _ in 0 }
        let types: [CGEventType] = [
            .keyDown, .keyUp, .flagsChanged, .scrollWheel, .mouseMoved,
            .leftMouseDown, .leftMouseUp, .leftMouseDragged,
            .rightMouseDown, .rightMouseUp, .rightMouseDragged,
            .otherMouseDown, .otherMouseUp, .otherMouseDragged,
        ]
        for changed in types {
            let after = ActInput { state, type in state == .hidSystemState && type == changed ? 1 : 0 }
            #expect(throws: ActInterruption.takeover) { try before.check(current: after) }
        }
    }

    @Test func focusMayChangeButAPreparedClickCannotMoveOrChangeMeaning() throws {
        var current = target
        current.element.states = ["focused"]
        try target.validate(current, clickAt: target.center)
        current.center = .zero
        #expect(throws: ActInterruption.changed("e1")) { try target.validate(current, clickAt: target.center) }
        current = target
        current.element.label = "Delete"
        #expect(throws: ActInterruption.changed("e1")) { try target.validate(current) }
        current = target
        current.pid = 43
        #expect(throws: ActInterruption.changed("e1")) { try target.validate(current) }
        current = target
        current.secure = true
        #expect(throws: ActInterruption.changed("e1")) { try target.validate(current) }
    }

    @Test func stoppedBatchDistinguishesAnUnverifiedWriteFromASkippedStep() {
        let done = ["1. Focused e1."]
        let skipped = ActInterruption.takeover.progress(done: done, total: 3)
        #expect(skipped.hasPrefix("1. Focused e1.\n"))
        #expect(skipped.contains("1 of 3 steps completed, 2 skipped"))
        #expect(skipped.contains("person took over"))
        let submitted = ActInterruption.valueSubmitted.progress(done: done, total: 3)
        #expect(submitted.contains("1 of 3 steps completed, 1 skipped"))
        #expect(submitted.contains("submitted"))
    }

    @Test func accessIsCheckedAgainAfterWaitingForTheAccessibilityTree() async {
        struct Withdrawn: Error {}
        let checks = Mutex(0)
        let expected = target
        await #expect(throws: Withdrawn.self) {
            try await AppElements().run {
                try $0.perform(expected, action: "press", value: nil) {
                    try checks.withLock { count in
                        count += 1
                        if count == 2 { throw Withdrawn() }
                    }
                }
            }
        }
        #expect(checks.withLock { $0 } == 2)
    }

    @Test func accessibilityQueueSeesCancellationOfTheCallingTask() async {
        let call = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            try await AppElements().run { _ in try Task.checkCancellation() }
        }
        await #expect(throws: CancellationError.self) { try await call.value }
    }
}
