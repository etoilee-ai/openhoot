import ApplicationServices
import Foundation
import OpenHootConnectorContracts
import XCTest

@testable import OpenHootDesktop

/// Only local AX value wrappers and opaque identities. No Accessibility reads, input or visible windows.
final class VoiceAXElementTests: XCTestCase {
    private let bounds = CGRect(x: -400, y: 0, width: 400, height: 360)

    private func key(_ id: pid_t) -> ElementKey {
        ElementKey(element: AXUIElementCreateApplication(id))
    }

    private func scene(
        pid: pid_t = 12, window: pid_t = 13, document: String? = "one", title: String? = "Page",
        focus: pid_t = 14, dx: CGFloat = 0
    ) -> VoiceAXBinding.Scene {
        .init(
            pid: pid, window: key(window), frame: bounds.offsetBy(dx: dx, dy: 0), title: title, document: document,
            focus: key(focus))
    }

    private func control(
        role: String = kAXButtonRole, subrole: String? = nil, title: String? = "Next",
        enabled: Bool? = true, hidden: Bool = false, focused: Bool = false, x: CGFloat = -180,
        identifier: String = "control", parent: pid_t = 15
    ) throws -> VoiceAXNode? {
        var position = CGPoint(x: x, y: 90)
        var size = CGSize(width: 80, height: 20)
        let fields: [String: Any] = [
            kAXRoleAttribute: role, kAXSubroleAttribute: subrole as Any, kAXTitleAttribute: title as Any,
            "AXPlaceholderValue": "Example", kAXEnabledAttribute: enabled as Any, kAXHiddenAttribute: hidden,
            kAXFocusedAttribute: focused, kAXWindowAttribute: key(13).element, kAXParentAttribute: key(parent).element,
            kAXPositionAttribute: try XCTUnwrap(AXValueCreate(.cgPoint, &position)),
            kAXSizeAttribute: try XCTUnwrap(AXValueCreate(.cgSize, &size)), kAXIdentifierAttribute: identifier,
        ]
        return VoiceAXNode(VoiceAXNode.attributes.map { fields[$0] as AnyObject })
    }

    func testObservationNeverRequestsInputOrSelection() throws {
        let excluded = [
            kAXValueAttribute, kAXSelectedTextAttribute, kAXSelectedTextRangeAttribute, kAXChildrenAttribute,
        ]
        XCTAssertTrue(Set(VoiceAXNode.attributes).isDisjoint(with: excluded))
        let field = try XCTUnwrap(control(role: kAXTextFieldRole, title: nil, focused: true))
        let item = try XCTUnwrap(field.listed(ref: "e8", in: bounds))
        XCTAssertNil(item.value)
        XCTAssertEqual(item.line, "e8 text_field placeholder=\"Example\" (focused)")
        XCTAssertNil(try control(role: kAXTextFieldRole, subrole: kAXSecureTextFieldSubrole))
    }

    func testRequiresVisibleEnabledControlWithMeaningfulLabel() throws {
        XCTAssertEqual(try control()?.listed(ref: "e1", in: bounds)?.line, "e1 button \"Next\"")
        XCTAssertNil(try control(hidden: true))
        for item in try [
            control(title: " "), control(enabled: nil), control(enabled: false),
            control(role: kAXStaticTextRole), control(x: -30), control(x: -600),
        ] {
            XCTAssertNil(item?.listed(ref: "e1", in: bounds))
        }
    }

    func testSiblingOrOverlayCannotStandInForTheIntendedControl() throws {
        let intended = key(15)
        let hit = key(37)
        let window = key(13)
        for role in [kAXStaticTextRole, kAXImageRole] {
            let caption = try XCTUnwrap(control(role: role))
            XCTAssertEqual(caption.hitControl(hit, window: window), intended)
            XCTAssertNil(caption.hitControl(hit, window: key(14)))
        }
        for role in [kAXButtonRole, kAXGroupRole, kAXTextFieldRole] {
            let other = try XCTUnwrap(control(role: role))
            XCTAssertNotEqual(other.hitControl(hit, window: window), intended)
            XCTAssertEqual(other.hitControl(hit, window: window), hit)
        }
    }

    func testOnlyTheSameObservationCanAuthorizeAnAction() throws {
        let node = try XCTUnwrap(control())
        let now = ContinuousClock.now
        let binding = VoiceAXBinding(scene: scene(), control: key(20), node: node, observed: now, point: nil)
        XCTAssertTrue(binding.matches(scene(), node: node, now: now))
        XCTAssertFalse(binding.matches(scene(), node: node, now: now + .seconds(15)))
        XCTAssertFalse(binding.matches(scene(), node: node, now: now - .milliseconds(1)))
        for current in [
            scene(pid: 11), scene(window: 22), scene(document: "two"), scene(document: nil),
            scene(title: "New page"), scene(focus: 23), scene(dx: 2),
        ] {
            XCTAssertFalse(binding.matches(current, node: node, now: now))
        }
        for changed in try [
            control(role: kAXCheckBoxRole), control(title: "Delete"), control(enabled: false), control(focused: true),
            control(x: -171), control(identifier: "reused"), control(parent: 17),
        ] {
            XCTAssertFalse(binding.matches(scene(), node: try XCTUnwrap(changed), now: now))
        }
    }

    func testNoReplayAfterARejectedReadOrAmbiguousWrite() throws {
        let elements = AppElements()
        let old = elements.freshRef()
        let other = elements.freshRef()
        XCTAssertNotEqual(old, other)
        elements.voiceBindings[old] = .init(
            scene: scene(), control: key(20), node: try XCTUnwrap(control()), observed: .now, point: nil)
        XCTAssertThrowsError(try elements.voiceControls(pid: ProcessInfo.processInfo.processIdentifier))
        XCTAssertTrue(elements.voiceBindings.isEmpty)
        XCTAssertThrowsError(try elements.voiceTarget(old))
        XCTAssertThrowsError(try VoiceAXBinding.checkReply(.cannotComplete)) { error in
            XCTAssertTrue(error is LocalToolOutcomeUnknown)
        }
        XCTAssertNoThrow(try VoiceAXBinding.checkReply(.success))
    }
}
