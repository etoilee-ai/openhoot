import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootPresentation

/// 语音记录 lists what was said, newest first: spoken tasks open their task, dictations are listed
/// beside them (owner 2026-12-01, 2026-12-02).
@Suite
struct OpenHootHistoryTests {
    private static func task(
        _ id: String, said: String?, at: Double, replica: Bool = false
    ) -> TaskSnapshot {
        var task = TaskSnapshot(
            id: id, seq: 1, origin: .user, kind: .research, title: "任务 \(id)",
            dispatchText: "正在处理 \(id)", status: .done, progress: nil, summary: nil, detail: nil,
            startedAt: at, finishedAt: at + 1_000)
        if let said { task.sources = [.init(meetingID: "m", quote: said, sentences: [], at: at)] }
        if replica { task.source = RecordSource(deviceId: "phone", deviceName: "iPhone") }
        return task
    }

    @Test func entriesAreWhatWasSaidNewestFirst() {
        let entries = OpenHootHistory.entries([
            Self.task("a", said: "查一下上海天气", at: 1_000_000),
            Self.task("b", said: "看一下 issue", at: 2_000_000),
        ])
        #expect(entries.map(\.said) == ["看一下 issue", "查一下上海天气"])
        #expect(entries.map(\.id) == ["b", "a"])
    }

    @Test func tasksFromTheSameWordsShareOneEntry() {
        let entries = OpenHootHistory.entries([
            Self.task("a", said: "查天气再发给我", at: 1_000_000),
            Self.task("b", said: "查天气再发给我", at: 1_000_500),
        ])
        #expect(entries.count == 1)
        #expect(Set(entries[0].taskIDs) == ["a", "b"])
    }

    @Test func withoutTheWordsTheDispatchLineStandsInAndOtherDevicesAreLeftOut() {
        let entries = OpenHootHistory.entries([
            Self.task("a", said: nil, at: 1_000_000),
            Self.task("p", said: "手机上说的", at: 2_000_000, replica: true),
        ])
        #expect(entries.map(\.said) == ["正在处理 a"])
    }

    @Test func openHootInputsAreListedAmongTheTasks() {
        let entries = OpenHootHistory.entries(
            [Self.task("a", said: "查一下上海天气", at: 2_000_000)],
            inputs: [
                .init(id: "in-1", text: "明天下午三点开会", at: 1_000_000),
                .init(id: "in-2", text: "好的，收到", at: 3_000_000),
            ])
        #expect(entries.map(\.said) == ["好的，收到", "查一下上海天气", "明天下午三点开会"])
        #expect(entries.map(\.kind) == [.input, .task, .input])
        #expect(entries[0].taskIDs.isEmpty)
    }
}
