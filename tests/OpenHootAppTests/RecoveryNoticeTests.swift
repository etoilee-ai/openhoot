import XCTest

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPageRendering
@testable import OpenHootPresentation
@testable import OpenHootViews

final class RecoveryNoticeTests: XCTestCase {
    private func state(_ error: String?) -> CoreState {
        var state = CoreState.initial
        state.error = error
        return state
    }

    func testDetectorFailureAndRecoveryDoNotAnnounceAnOldGapAgain() {
        let gap = "约 5 秒音频未能恢复，请补充遗漏内容"
        let failed = state("任务识别失败；\(gap)")
        XCTAssertEqual(state(gap).newErrorNotice(comparedTo: state(nil)), gap)
        XCTAssertEqual(failed.newErrorNotice(comparedTo: state(gap)), "任务识别失败")
        XCTAssertNil(state(gap).newErrorNotice(comparedTo: failed))
        XCTAssertNil(state(nil).newErrorNotice(comparedTo: state(gap)))
    }

    func testNewRetryAndFatalMessagesStillAnnounceWhileTheGapPersists() {
        let gap = "约 5 秒音频未能恢复"
        let first = state("1 秒后重试（1/10）；\(gap)")
        let second = state("2 秒后重试（2/10）；\(gap)")
        XCTAssertEqual(second.newErrorNotice(comparedTo: first), "2 秒后重试（2/10）")
        XCTAssertEqual(state("采集已停止；\(gap)").newErrorNotice(comparedTo: second), "采集已停止")
    }

    func testReorderingAndDuplicatesStayQuietButARecurrentErrorAnnounces() {
        XCTAssertNil(state("gap；failure").newErrorNotice(comparedTo: state("failure；gap")))
        XCTAssertEqual(state("failure；failure").newErrorNotice(comparedTo: state(nil)), "failure")
        XCTAssertEqual(state("failure").newErrorNotice(comparedTo: state(nil)), "failure")
    }
}
