import ApplicationServices
import Foundation
import Testing

@testable import OpenHootDesktop

@Suite
struct VoiceKeyboardTargetTests {
    private typealias Target = VoiceKeyboardTarget<VoiceKeyboardElement>

    private func target(
        pid: pid_t = 81, origin: CGFloat = -1050, document: String = "first",
        field: String? = "address", value: String = "", selection: Int = 0, editable: Bool = true
    ) -> Target {
        Target(
            pid: 41, window: .init(object: AXUIElementCreateApplication(pid)),
            frame: CGRect(x: 219, y: origin, width: 1728, height: 994), document: document, title: "Example",
            focus: field, editable: editable, value: value, selection: NSRange(location: 0, length: selection),
            recipient: field.map { _ in VoiceKeyboardElement(object: AXUIElementCreateApplication(88)) })
    }

    @Test func incompleteFocusReadUsesOneIndependentLookupWithoutAssumingMissing() throws {
        let field = AXUIElementCreateApplication(81)
        var reads = 0
        let confirmed = try VoiceKeyboardElement.readFocus(field) {
            reads += 1
            return (.cannotComplete, nil)
        }
        #expect(confirmed == field)
        #expect(reads == 0)
        let recovered = try VoiceKeyboardElement.readFocus(NSNull()) {
            reads += 1
            return (.success, field)
        }
        #expect(recovered == field)
        #expect(reads == 1)
        let absent = try VoiceKeyboardElement.readFocus(NSNull()) { (.noValue, nil) }
        #expect(absent == nil)
        for error in [AXError.success, .cannotComplete, .apiDisabled, .invalidUIElement] {
            #expect(throws: ActInterruption.changed("Focus")) {
                try VoiceKeyboardElement.readFocus(NSNull()) { (error, nil) }
            }
        }
    }

    @Test func alreadyFocusedLocationShortcutCanContinueButAnUnrelatedNoOpCannot() throws {
        let address = target()
        let location = try KeyChord("cmd+l")
        let tab = try KeyChord("cmd+t")
        #expect(address.accepts(address, typed: nil, changed: false, key: location))
        #expect(!address.accepts(address, typed: nil, changed: false, key: tab))
        let page = target(field: nil, editable: false)
        #expect(!page.accepts(page, typed: nil, changed: false, key: location))
        #expect(page.accepts(address, typed: nil, changed: false, key: location))
    }

    @Test func sameGeometryAndTitleCannotStandInForAXIdentity() throws {
        let address = target()
        let location = try KeyChord("cmd+l")
        let tab = try KeyChord("cmd+t")
        #expect(!address.accepts(target(pid: 82), typed: nil, changed: true, key: location))
        #expect(!address.accepts(target(origin: -1040), typed: nil, changed: true, key: location))
        #expect(address.accepts(target(document: "second"), typed: nil, changed: true, key: tab))
        #expect(address != target(selection: 1))
    }

    @Test func staleWorkingWindowCannotVetoOrRedirectAVerifiedRecipient() throws {
        let snapshot = target()
        let bound = VoiceKeyboardWindow(pid: snapshot.pid, window: snapshot.window)
        let old = target(pid: 82).window.object
        let current = snapshot.window.object
        let resolved = try bound.resolve(pid: snapshot.pid, focused: current, cached: old)
        #expect(CFEqual(resolved, current))
        #expect(!CFEqual(resolved, old))
        #expect(throws: ActInterruption.changed("Window")) {
            try bound.resolve(pid: snapshot.pid, focused: old, cached: old)
        }
        #expect(throws: ActInterruption.changed("Window")) {
            try bound.resolve(pid: snapshot.pid, focused: nil, cached: current)
        }
        #expect(throws: ActInterruption.changed("Window")) {
            try bound.resolve(pid: snapshot.pid + 1, focused: current, cached: current)
        }
    }

    @Test func finalDispatchStillRequiresTheExactFocusAndWindow() {
        let snapshot = target()
        let other = target(pid: 82).window
        #expect(snapshot.matchesDestination(window: snapshot.window, focus: snapshot.recipient))
        #expect(!snapshot.matchesDestination(window: other, focus: snapshot.recipient))
        #expect(!snapshot.matchesDestination(window: snapshot.window, focus: other))
        #expect(!snapshot.matchesDestination(window: snapshot.window, focus: nil))
        let shortcut = target(field: nil, editable: false)
        #expect(shortcut.matchesDestination(window: shortcut.window, focus: nil))
        #expect(!shortcut.matchesDestination(window: shortcut.window, focus: snapshot.recipient))
    }

    @Test func followingSubmitNeedsTheExactTextAndActualRecipient() {
        let before = target()
        let supplied = "https://example.org/"
        var after = target(value: supplied)
        #expect(before.accepts(after, typed: supplied, changed: false))
        after.recipient = .init(object: AXUIElementCreateApplication(89))
        #expect(!before.accepts(after, typed: supplied, changed: true))
        #expect(!before.accepts(target(document: "second", value: supplied), typed: supplied, changed: true))
        #expect(!before.accepts(target(value: supplied + "more"), typed: supplied, changed: true))
    }
}
