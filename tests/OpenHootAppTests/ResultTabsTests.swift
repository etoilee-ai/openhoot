import XCTest

@testable import OpenHootDesktop
@testable import OpenHootPresentation

final class ResultTabsTests: XCTestCase {
    func testANewPageOpensAsTheLastTabAndIsShown() {
        var tabs = ResultTabs<String>()
        tabs.open("weather")
        tabs.open("report")
        XCTAssertEqual(tabs.order, ["weather", "report"])
        XCTAssertEqual(tabs.active, "report")
        tabs.open("weather")
        XCTAssertEqual(tabs.order, ["weather", "report"], "Reopening keeps the tab where it is")
        XCTAssertEqual(tabs.active, "weather")
    }

    func testABackgroundTabWaitsWithoutLeavingTheShownPage() {
        var tabs = ResultTabs<String>()
        tabs.append("first")
        XCTAssertEqual(tabs.active, "first", "With nothing shown yet, the only tab is shown")
        tabs.append("second")
        XCTAssertEqual(tabs.order, ["first", "second"])
        XCTAssertEqual(tabs.active, "first")
    }

    func testANewPageShowsAtOnceUnlessThePersonIsTyping() {
        XCTAssertEqual(ResultPageStep.arriving(windowOpen: false, typing: false), .show)
        XCTAssertEqual(ResultPageStep.arriving(windowOpen: true, typing: false), .show)
        XCTAssertEqual(ResultPageStep.arriving(windowOpen: false, typing: true), .holdBack)
        XCTAssertEqual(ResultPageStep.arriving(windowOpen: true, typing: true), .addBackground)
    }

    func testAPageThatWaitedShowsOnceCompleteUnlessThePersonStillTypes() {
        XCTAssertEqual(ResultPageStep.completed(windowOpen: false, typing: false), .show)
        XCTAssertEqual(ResultPageStep.completed(windowOpen: true, typing: false), .show)
        XCTAssertEqual(ResultPageStep.completed(windowOpen: false, typing: true), .notify)
        XCTAssertEqual(ResultPageStep.completed(windowOpen: true, typing: true), .markUnseen)
    }

    func testOnlyKeysPressedOutsideOpenHootCountAsTypingElsewhere() {
        XCTAssertTrue(
            UserActivity.isTypingElsewhere(openHootHasKeyboard: false, secondsSinceKey: 1, within: 5))
        XCTAssertFalse(
            UserActivity.isTypingElsewhere(openHootHasKeyboard: false, secondsSinceKey: 6, within: 5))
        XCTAssertFalse(
            UserActivity.isTypingElsewhere(openHootHasKeyboard: true, secondsSinceKey: 1, within: 5),
            "Keys in OpenHoot, including a result panel that took the keyboard, are not elsewhere")
    }

    func testClosingAPageHandsTheKeyboardToTheFrontOrdinaryWindowBeneathIt() {
        func window(_ owner: pid_t, layer: Int = 0, alpha: Double = 1, size: CGFloat = 400)
            -> [String: Any]
        {
            [
                kCGWindowOwnerPID as String: owner, kCGWindowLayer as String: layer,
                kCGWindowAlpha as String: alpha,
                kCGWindowBounds as String: [
                    "X": CGFloat(0), "Y": CGFloat(0), "Width": size, "Height": size,
                ],
            ]
        }
        XCTAssertEqual(
            FocusHandoff.frontOwner(of: [
                window(1, layer: 3), window(2, alpha: 0), window(3, size: 1), window(4), window(5),
            ]), 4, "Floating panels, transparent and empty windows are not what the person sees")
        XCTAssertNil(FocusHandoff.frontOwner(of: [window(1, layer: 25)]))
        XCTAssertNil(FocusHandoff.frontOwner(of: []))
    }

    func testClosingTheShownTabShowsItsRightNeighbourThenTheLeftOne() {
        var tabs = ResultTabs<String>()
        for id in ["a", "b", "c"] { tabs.open(id) }
        tabs.select("b")
        tabs.close("b")
        XCTAssertEqual(tabs.active, "c")
        tabs.close("c")
        XCTAssertEqual(tabs.active, "a")
        tabs.close("a")
        XCTAssertNil(tabs.active)
        XCTAssertTrue(tabs.order.isEmpty)
    }

    func testClosingAnotherTabKeepsTheShownOne() {
        var tabs = ResultTabs<String>()
        for id in ["a", "b", "c"] { tabs.open(id) }
        tabs.close("a")
        XCTAssertEqual(tabs.order, ["b", "c"])
        XCTAssertEqual(tabs.active, "c")
        tabs.close("missing")
        tabs.select("missing")
        XCTAssertEqual(tabs.active, "c")
    }

    func testCyclingWrapsAround() {
        var tabs = ResultTabs<String>()
        for id in ["a", "b", "c"] { tabs.open(id) }
        tabs.cycle(by: 1)
        XCTAssertEqual(tabs.active, "a")
        tabs.cycle(by: -1)
        XCTAssertEqual(tabs.active, "c")
        tabs.closeAll()
        tabs.cycle(by: 1)
        XCTAssertNil(tabs.active)
    }

    func testTabsFitTheirTitlesAndKeepRoomForClosingAtTheWidthLimit() {
        let short = ResultTabMetrics.tabWidth(titleWidth: 24)
        let longer = ResultTabMetrics.tabWidth(titleWidth: 96)
        XCTAssertEqual(
            short, 82, "Short titles keep fixed icon and close slots, without a minimum width")
        XCTAssertEqual(longer - short, 72, "Only the title length changes the tab width")
        XCTAssertEqual(ResultTabMetrics.tabWidth(titleWidth: 400), 180)
        XCTAssertEqual(
            ResultTabMetrics.tabWidth(titleWidth: 400, availableWidth: 100), 100,
            "The active tab and its close button fit even in a narrow viewport")

        let widths = [short, longer, ResultTabMetrics.maximumTabWidth]
        XCTAssertLessThan(ResultTabMetrics.stripWidth(tabWidths: widths), 450)
        XCTAssertGreaterThan(ResultTabMetrics.stripWidth(tabWidths: widths + widths), 450)
        XCTAssertEqual(ResultTabMetrics.stripWidth(tabWidths: []), 0)
    }
}
