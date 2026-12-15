import AppKit
import XCTest

@testable import OpenHootDesktop

final class FieldAncestryTests: XCTestCase {
    /// The handles distinguish nodes. All attributes come from the fixture, never a running app.
    private func ancestry(
        _ roles: [String?], matching page: AXUIElement? = nil, markers: [Int: String] = [:],
        missingAttributes: Int? = nil
    ) -> AppElements.FieldAncestry {
        var index = 0
        return AppElements.ancestry(
            of: AXUIElementCreateApplication(11), matching: page, role: { _ in roles[index] },
            attributes: { _ in
                if index == missingAttributes { return nil }
                return [kAXRoleAttribute, markers[index]].compactMap { $0 }
            },
            parent: { _ in
                index += 1
                guard roles.indices.contains(index) else { return nil }
                return AXUIElementCreateApplication(pid_t(11 + index))
            })
    }

    func testOnlyACompleteNativeChainPermitsWriting() {
        for root in [kAXWindowRole, kAXApplicationRole] {
            guard case .native = ancestry([kAXTextFieldRole, kAXGroupRole, root]) else {
                return XCTFail("Missing native root \(root)")
            }
        }
    }

    func testDOMMarkersWithoutAPageNeverAuthorizeANativeWrite() {
        for marker in [[0: "AXDOMIdentifier"], [1: "AXDOMClassList"]] {
            guard case .unknown = ancestry([kAXTextFieldRole, kAXGroupRole, kAXWindowRole], markers: marker) else {
                return XCTFail("DOM marker \(marker) was ignored")
            }
        }
    }

    func testIncompleteOrExhaustedChainsAreUnknown() {
        let deep = [kAXTextFieldRole] + Array(repeating: kAXGroupRole, count: 63) + [kAXWindowRole]
        for result in [
            ancestry([kAXTextFieldRole, kAXGroupRole]),
            ancestry([kAXTextFieldRole, nil, kAXWindowRole]),
            ancestry([kAXTextFieldRole, kAXUnknownRole, kAXWindowRole]),
            ancestry([kAXTextFieldRole, kAXWindowRole], missingAttributes: 1),
            ancestry(deep),
        ] {
            guard case .unknown = result else { return XCTFail("Inconclusive ancestry") }
        }
    }

    func testAConfirmedPageRetainsItsOwnElementEvenAfterADOMMarker() {
        let roles = [kAXTextAreaRole, kAXGroupRole, "AXWebArea", kAXWindowRole]
        for markers in [[:], [0: "AXDOMIdentifier"]] {
            guard case .web(let page) = ancestry(roles, markers: markers) else {
                return XCTFail("The page must remain available to Computer Use")
            }
            XCTAssertTrue(CFEqual(page, AXUIElementCreateApplication(13)))
        }
    }

    func testNearestFrameAndCapturedPageCanBeDifferentAncestors() {
        let roles = [kAXTextAreaRole, "AXWebArea", kAXGroupRole, "AXWebArea", "AXWebArea", kAXWindowRole]
        let original = AXUIElementCreateApplication(14)
        guard case .web(let nearest) = ancestry(roles),
            case .web(let matched) = ancestry(roles, matching: original)
        else { return XCTFail("Expected both the nested frame and the captured page") }
        XCTAssertTrue(CFEqual(nearest, AXUIElementCreateApplication(12)))
        XCTAssertTrue(CFEqual(matched, original))
    }

    func testMissingOrUnreachablePageNeverMakesAFrameNative() {
        let frame = [kAXTextFieldRole, "AXWebArea"]
        let original = AXUIElementCreateApplication(75)
        for roles in [frame, frame + ["AXWebArea", kAXWindowRole], frame + Array(repeating: "AXWebArea", count: 63)] {
            guard case .unknown = ancestry(roles, matching: original) else {
                return XCTFail("The captured page must occur within the bounded parent chain")
            }
        }
    }
}
