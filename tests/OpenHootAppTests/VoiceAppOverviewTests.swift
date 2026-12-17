import CoreGraphics
import XCTest

@testable import OpenHootDesktop

final class VoiceAppOverviewTests: XCTestCase {
    private typealias Window = VoiceAppOverview.Window
    private typealias Surface = VoiceAppOverview.Surface
    private let frame = CGRect(x: 219, y: -1050, width: 1728, height: 994)
    private let panel = CGRect(x: 520, y: -704, width: 186, height: 88)

    private func row(_ id: CGWindowID, _ frame: CGRect, pid: pid_t = 17, layer: Int = 0) -> Surface {
        .init(pid: pid, id: id, frame: frame, layer: layer)
    }

    private func main(_ focused: Bool = false) -> Window {
        .init(frame: frame, kind: .standard, focused: focused, main: true)
    }

    private func dialog(_ frame: CGRect, focused: Bool = true) -> Window {
        .init(frame: frame, kind: .dialog, focused: focused, main: false)
    }

    private func select(_ rows: [Surface], _ windows: [Window]) -> [CGWindowID] {
        VoiceAppOverview.select(pid: 17, rows: rows, windows: windows).map(\.id)
    }

    func testCompositesOnlyVerifiedMainAndItsForegroundDialog() {
        let rows = [row(55, frame, pid: 31), row(9, panel, layer: 3), row(8, frame)]
        XCTAssertEqual(select(rows, [main(), dialog(panel)]), [8, 9])
        XCTAssertEqual(select(rows, [dialog(panel, focused: false), main(true)]), [8, 9])
        XCTAssertEqual(select(rows, [main(), dialog(panel, focused: false)]), [8, 9])
    }

    func testDetachedToolDoesNotDisplaceTheMainWindowOrExpandTheCapture() {
        let outside = panel.offsetBy(dx: 0, dy: 1200)
        let rows = [row(9, outside), row(8, frame)]
        XCTAssertEqual(select(rows, [main(), dialog(outside)]), [8])
        XCTAssertEqual(select([row(8, frame)], [main(true)]), [8])
    }

    func testOnlyTheFocusedDialogSurvivesAmbiguousMainWindows() {
        let sibling = frame.offsetBy(dx: 100, dy: 0)
        let other = Window(frame: sibling, kind: .standard, focused: false, main: false)
        let rows = [row(9, panel), row(8, frame), row(7, sibling)]
        XCTAssertEqual(select(rows, [main(), dialog(panel), other]), [9])
        XCTAssertEqual(select([row(9, panel)], [dialog(panel)]), [9])
        XCTAssertEqual(select(Array(rows.dropFirst()), [main(true), other]), [])
    }

    func testUnverifiedSourcesNeverEnterTheAllowList() {
        let orphan = Window(frame: frame, kind: .standard, focused: false, main: false)
        XCTAssertEqual(select([row(8, frame)], [orphan]), [])
        XCTAssertEqual(select([row(9, panel), row(8, frame)], [main(true), dialog(panel)]), [])
        XCTAssertEqual(select([row(8, frame, pid: 31)], [main(true)]), [])
        XCTAssertEqual(select([row(8, frame), row(7, frame)], [main(true)]), [])
        XCTAssertEqual(select([row(8, frame)], [main(true), main()]), [])
        XCTAssertEqual(select([row(8, frame.offsetBy(dx: 1, dy: 0))], [main(true)]), [])
        XCTAssertEqual(select([row(0, frame)], [main(true)]), [])
        XCTAssertEqual(select([row(8, frame, layer: 2)], [main(true)]), [])
        XCTAssertEqual(select([row(9, panel, layer: 100)], [dialog(panel)]), [])
        XCTAssertEqual(select([row(9, panel), row(8, frame)], [main(true)]), [])
        let other = Window(frame: frame, kind: .other, focused: true, main: true)
        XCTAssertEqual(select([row(8, frame)], [other]), [])
    }
}
