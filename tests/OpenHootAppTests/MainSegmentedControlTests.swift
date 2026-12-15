import OpenHootContracts
import OpenHootInterface
import SwiftUI
import XCTest

@testable import OpenHootViews

@MainActor final class MainSegmentedControlTests: XCTestCase {
    func testDeferredRowsCanBeBuiltOffMainAndSelectedOnMain() async {
        let options: [MainSegmentedControl<Bool>.Option] = [(false, "Official"), (true, "Custom")]
        var choices: [Bool] = []
        let control = MainSegmentedControl(options: options, selection: false) { choices.append($0) }
        let makeRow = control.segmentContent

        let buttons = await Task.detached {
            dispatchPrecondition(condition: .notOnQueue(.main))
            let rows = ForEach(options, id: \.value, content: makeRow)
            return rows.data.map(rows.content)
        }.value
        XCTAssertEqual(buttons.map(\.title), ["Official", "Custom"])
        XCTAssertEqual(buttons.map(\.selected), [true, false])
        XCTAssertTrue(choices.isEmpty)
        buttons[1].action()
        XCTAssertEqual(choices, [true])
    }
}
