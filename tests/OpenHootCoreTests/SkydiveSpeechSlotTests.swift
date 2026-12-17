import Foundation
import OpenHootContracts
import XCTest

@testable import OpenHootApplication

final class SkydiveSpeechSlotTests: XCTestCase {
    private let surface = SkydiveScreenContext(
        id: UUID(), app: "Sample", focus: "group", controls: ["标题"], controlRoles: ["text_field"])
    private let table = "@s:e1 textfield 标题 [focused] [can type] [empty]"

    func testOnlyTheBoundFieldCanReceiveTheFinalLiteral() throws {
        let slot = try XCTUnwrap(SkydiveSpeechSlot("在标题输入「未", surface: surface, controls: table))
        XCTAssertTrue(slot.accepts("在标题输入「新的草"))
        XCTAssertFalse(slot.accepts("在标题输入「新", final: true))
        XCTAssertFalse(slot.accepts("在备注输入「新」", final: true))
        XCTAssertFalse(slot.accepts("在标题输入「新」再提交", final: true))
        XCTAssertFalse(slot.accepts("在标题输入「新\n」", final: true))
        XCTAssertEqual(slot.tentative, "在标题输入「⟪VALUE⟫」")
        let proposal = SkydiveProposal(
            name: "desktop_type", arguments: Data(#"{"ref_id":"@s:e1","text":"⟪VALUE⟫"}"#.utf8))
        let call = try XCTUnwrap(slot.bind(proposal, to: "在标题输入「新\"记录」。"))
        XCTAssertEqual(
            try JSONDecoder().decode([String: String].self, from: call.arguments),
            ["ref_id": "@s:e1", "text": "新\"记录"])
        for fields in [
            ["ref_id": "@s:e2", "text": "⟪VALUE⟫"], ["ref_id": "@s:e1", "text": "guess"],
            ["ref_id": "@s:e1", "text": "⟪VALUE⟫", "submit": "true"],
        ] {
            let call = SkydiveProposal(name: "desktop_type", arguments: try JSONEncoder().encode(fields))
            XCTAssertNil(slot.bind(call, to: "在标题输入「新」。"))
        }
        XCTAssertNil(slot.bind(.init(name: "desktop_click", arguments: proposal.arguments), to: "在标题输入「新」。"))
    }

    func testAmbiguousOrMissingFieldFallsBackToOrdinaryPlanning() {
        XCTAssertNil(SkydiveSpeechSlot("在标题输入「", surface: surface, controls: table + "\n@s:e2 textfield 标题"))
        XCTAssertNil(SkydiveSpeechSlot("在标题输入「", surface: surface, controls: "@s:e1 textfield 标题栏"))
        XCTAssertNil(SkydiveSpeechSlot("在备注输入「", surface: surface, controls: table))
        XCTAssertNil(SkydiveSpeechSlot("在标题输入「", surface: surface, controls: "@s:e1 button 标题"))
    }
}
