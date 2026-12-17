import CoreGraphics
import Foundation
import Synchronization
import Testing

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation

/// What Computer Use shows the person while it works (owner 2026-12-03): the island's line, the
/// OpenHoot pointer, waiting for the person before acting in front, and giving the front back. The
/// pointer's drawing and real apps are verified by hand.
@Suite @MainActor
struct ComputerUsePresenceTests {
    @MainActor private final class Pointer: ComputerUsePointing {
        var calls: [String] = []
        func approach(_ target: CGRect) async { calls.append("approach") }
        var clickThroughWindow: CGWindowID? = 71
        func track(_ target: CGRect) { calls.append("track") }
        func follow(_ point: CGPoint) { calls.append("follow") }
        func click(at point: CGPoint) { calls.append("click") }
        func pause(_ paused: Bool) { calls.append(paused ? "pause" : "resume") }
        func leave() { calls.append("leave") }
        func stepAside(_ aside: Bool) { calls.append(aside ? "aside" : "back") }
    }

    @MainActor private final class Person {
        var idle: TimeInterval = 10
    }

    private func presence(_ person: Person, _ pointer: Pointer) -> ComputerUsePresence {
        let presence = ComputerUsePresence(idle: { _ in person.idle })
        presence.pointer = pointer
        return presence
    }

    private func eventually(within seconds: Double = 2, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
    }

    @Test func actingInFrontWaitsUntilThePersonStopsUsingTheComputer() async throws {
        let person = Person()
        person.idle = 0.2
        let pointer = Pointer()
        let presence = presence(person, pointer)
        var told: [ComputerUsePresence.Activity?] = []
        presence.onActivity = { told.append($0) }
        presence.act(in: "备忘录")
        let waiting = Task { try await presence.waitForPerson(in: "备忘录", check: {}) }
        try await eventually { presence.activity == .waiting(app: "备忘录") }
        #expect(presence.activity == .waiting(app: "备忘录"))
        #expect(pointer.calls == ["pause"], "The pointer dims while OpenHoot waits")

        person.idle = ComputerUsePresence.quiet
        try await waiting.value
        #expect(presence.activity == .acting(app: "备忘录"))
        #expect(pointer.calls == ["pause", "resume"])
        #expect(told == [.acting(app: "备忘录"), .waiting(app: "备忘录"), .acting(app: "备忘录")])
    }

    @Test func voiceTakesOverAWaitWithoutFlashingAnActivePointer() async throws {
        let person = Person()
        person.idle = 0
        let pointer = Pointer()
        let presence = presence(person, pointer)
        let control = presence.control
        let ticket = try control.ticket()
        let waiting = Task {
            try await presence.waitForPerson(in: "Notes", check: { try control.check(ticket) })
        }
        try await eventually { presence.activity == .waiting(app: "Notes") }
        presence.voiceInput(true)
        presence.voiceInput(true)
        await #expect(throws: ActInterruption.guidance) { try await waiting.value }
        #expect(pointer.calls == ["pause"])
        presence.voiceInput(false)
        presence.voiceInput(false)
        #expect(pointer.calls == ["pause", "resume"])
    }

    @Test func aPersonAwayFromTheComputerIsNotWaitedFor() async throws {
        let pointer = Pointer()
        let presence = presence(Person(), pointer)
        presence.act(in: "Safari")
        try await presence.waitForPerson(in: "Safari", check: {})
        #expect(presence.activity == .acting(app: "Safari"))
        #expect(pointer.calls.isEmpty)
    }

    @Test func aCancelledTaskStopsWaiting() async throws {
        struct Cancelled: Error {}
        let person = Person()
        person.idle = 0
        let pointer = Pointer()
        let presence = presence(person, pointer)
        presence.act(in: "Lark")
        await #expect(throws: Cancelled.self) {
            try await presence.waitForPerson(in: "Lark", check: { throw Cancelled() })
        }
        #expect(presence.activity == .acting(app: "Lark"))
        #expect(pointer.calls == ["pause", "resume"])
    }

    @Test func readingBetweenActionsInTheSameAppStillTellsOfTheWork() {
        let presence = presence(Person(), Pointer())
        presence.look(in: "备忘录")
        #expect(presence.activity == .looking(app: "备忘录"))
        presence.act(in: "备忘录")
        presence.look(in: "备忘录")
        #expect(presence.activity == .acting(app: "备忘录"))
        presence.look(in: "Safari")
        #expect(presence.activity == .looking(app: "Safari"))
    }

    @Test func voiceInputTracksDeliveredActionsWithoutWaitingForAPointerFlight() async throws {
        let pointer = Pointer()
        let presence = presence(Person(), pointer)
        presence.tasksRunning(true)
        presence.setVoiceSessionActive(true)
        presence.act(in: "Browser")
        await presence.approach(CGRect(x: 100, y: 100, width: 80, height: 20))
        presence.click(at: CGPoint(x: 140, y: 110))
        presence.settled()
        #expect(presence.activity == .acting(app: "Browser"))
        try await eventually { presence.activity == nil }
        #expect(presence.activity == nil)
        #expect(pointer.calls == ["track", "click"])
        #expect(presence.voicePointerWindow == 71)
        presence.followStroke(CGPoint(x: 142, y: 111))
        presence.indicateVoiceClick(at: CGPoint(x: 142, y: 111))
        presence.setVoiceSessionActive(false)
        #expect(presence.voicePointerWindow == nil)
        presence.followStroke(.zero)
        presence.indicateVoiceClick(at: .zero)
        #expect(pointer.calls == ["track", "click", "follow", "click", "leave"])
        pointer.calls.removeAll()
        await presence.approach(CGRect(x: 100, y: 100, width: 80, height: 20))
        presence.click(at: CGPoint(x: 140, y: 110))
        #expect(pointer.calls == ["approach", "click"])
    }

    @Test func voiceReadReleasesSameAppActionAndSessionEndRetiresPendingIcons() async throws {
        let presence = presence(Person(), Pointer())
        presence.setVoiceSessionActive(true)
        presence.act(in: "Notes")
        presence.settled()
        presence.look(in: "Notes")
        #expect(presence.activity == .acting(app: "Notes"))
        try await eventually { presence.activity == .looking(app: "Notes") }
        #expect(presence.activity == .looking(app: "Notes"))
        presence.act(in: "Notes")
        presence.settled()
        presence.setVoiceSessionActive(false)
        #expect(presence.activity == nil)
        presence.act(in: "Editor")
        presence.look(in: "Editor")
        #expect(presence.activity == .acting(app: "Editor"))
    }

    @Test func thePointerLeavesAndTheLineEndsWhenNoTaskRuns() async {
        let pointer = Pointer()
        let presence = presence(Person(), pointer)
        presence.tasksRunning(true)
        presence.act(in: "备忘录")
        await presence.approach(CGRect(x: 100, y: 100, width: 80, height: 20))
        presence.click(at: CGPoint(x: 140, y: 110))
        presence.settled()
        #expect(presence.activity == .acting(app: "备忘录"), "The line stays a moment after a call")

        presence.tasksRunning(false)
        #expect(presence.activity == nil)
        #expect(pointer.calls == ["approach", "click", "leave"])
    }

    @Test func thePointerOnlyFliesToATargetOnScreen() async {
        let pointer = Pointer()
        let presence = presence(Person(), pointer)
        await presence.approach(nil)
        await presence.approach(.zero)
        presence.tasksRunning(true)
        presence.tasksRunning(false)
        #expect(pointer.calls.isEmpty, "Nothing to fly to, and nothing to leave")
    }

    /// OpenHoot's own input hides the person's from the system: they last used the computer when they
    /// did before OpenHoot began posting.
    @Test func openHootsOwnKeysAndClicksAreNotThePersons() {
        let own = UserActivity.OwnInput(start: 1.2, end: 1, idleBefore: 0.4)
        #expect(UserActivity.personIdle(sinceInput: 1.1, own: own) == 1.6)
        #expect(UserActivity.personIdle(sinceInput: 0.8, own: own) == 1.6, "a moment after OpenHoot's")
        #expect(UserActivity.personIdle(sinceInput: 0.5, own: own) == 0.5, "the person's, after")
        #expect(UserActivity.personIdle(sinceInput: 1.3, own: own) == 1.3, "the person's, before")
        #expect(UserActivity.personIdle(sinceInput: 3, own: nil) == 3)
    }

    @Test func thePersonsUseJustBeforeOpenHootsInputStillCounts() {
        let sinceInput = Mutex(0.3)
        let presence = ComputerUsePresence(idle: {
            UserActivity.personIdle(sinceInput: sinceInput.withLock { $0 }, own: $0)
        })
        presence.postingInput()
        // OpenHoot's paste is now the latest input the system knows of.
        sinceInput.withLock { $0 = 0 }
        presence.postedInput()
        #expect(presence.personIdle < ComputerUsePresence.quiet)
    }

    // MARK: Island

    private func model() -> ActivityOverlayModel {
        ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: true, notchWidth: 185, rowHeight: 32, topInset: 0, centerX: 864,
                topY: 1117, screenWidth: 1728))
    }

    /// The screen a spoken task read as it began shows as the eyes alone, with no words under the
    /// notch (owner 2026-12-07), for as long as the capsule is up.
    @Test func theEyesStayWithTheCapsuleWithoutWords() {
        let model = model()
        let idle = model.layout
        model.watchScreen(true)
        #expect(model.presence == .screen)
        #expect(model.presenceLine == nil)
        #expect(Presence.screen.line(in: .chinese) == nil)
        #expect(!model.showsGlance && !model.open)
        #expect(
            model.layout.width == model.geometry.compactWidth, "Room for the eyes in the left wing")
        #expect(model.layout.height == idle.height)

        model.watchScreen(false)
        #expect(model.presence == nil, "The eyes leave with the capsule")
        #expect(model.layout == idle)
    }

    @Test func computerUseAtWorkTellsMoreThanTheEyes() {
        let model = model()
        model.watchScreen(true)
        model.setComputerUse(.acting(app: "备忘录"))
        #expect(model.presence == .acting(app: "备忘录"))
        #expect(Presence.acting(app: "备忘录").line(in: .chinese) == "正在操作「备忘录」")
        model.setComputerUse(.waiting)
        #expect(model.presence == .waiting)
        #expect(Presence.waiting.line(in: .chinese) == "等待你操作完，随后自动继续")
        #expect(Presence.waiting.line(in: .english) == "Waiting for you to finish")
        model.setComputerUse(nil)
        #expect(model.presence == .screen)
    }
}
