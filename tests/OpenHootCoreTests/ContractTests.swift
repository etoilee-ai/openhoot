import Foundation
import OpenHootContracts
import XCTest

final class ContractTests: XCTestCase {
    func testLegacyStateRemainsDecodableAndReportsNoPageProtocol() throws {
        let data = Data(
            #"{"capture":"off","network":"weak","lagMs":3400,"error":null,"source":"microphone"}"#.utf8
        )
        let state = try JSONDecoder().decode(CoreState.self, from: data)
        XCTAssertNil(state.protocolVersion)
        XCTAssertNil(state.wakeID)
        XCTAssertEqual(state.capture, .off)
        XCTAssertEqual(state.network, .weak)
        XCTAssertEqual(state.lagMs, 3400)
    }

    func testPageRetryIdentityAndNullableTaskFieldsRoundTrip() throws {
        let id = UUID()
        let command = AppMessage.pageGenerate(id: "t1", revision: 3, retry: true, requestID: id)
        let decoded = try JSONDecoder().decode(AppMessage.self, from: JSONEncoder().encode(command))
        guard case .pageGenerate("t1", 3, true, id) = decoded else {
            return XCTFail("Lost page request identity")
        }
        let task = TaskSnapshot(
            id: "t1", seq: 1, origin: .user, kind: .research, title: "Fixture", dispatchText: "",
            status: .done, startedAt: 1, revision: 3)
        let object =
            try JSONSerialization.jsonObject(with: JSONEncoder().encode(task)) as! [String: Any]
        for key in ["progress", "summary", "detail", "finishedAt"] {
            XCTAssertTrue(object[key] is NSNull, key)
        }
        XCTAssertEqual(
            try JSONDecoder().decode(TaskSnapshot.self, from: JSONEncoder().encode(task)), task)
    }

    func testParentControlFrameCarriesOnlyLocalBindingsAndTheLoopbackToken() throws {
        let frame = ParentControlFrame(kind: "bootstrap", localToken: "local-token")
        let data = try JSONEncoder().encode(frame)
        XCTAssertEqual(
            try JSONSerialization.jsonObject(with: data) as? [String: String],
            ["kind": "bootstrap", "localToken": "local-token"])
    }

    func testRejectsRetiredCommandsAndImplicitCapture() {
        for message in [
            #"{"type":"record.removed","kind":"meeting","id":"m1","tasks":["t1"]}"#,
            #"{"type":"record.removed","kind":"task","id":"t1","tasks":["t1","t2"]}"#,
            #"{"type":"hotwords","hotwords":{}}"#,
            #"{"type":"meeting.summary","id":"m1","summary":"Earlier summary"}"#,
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(CoreMessage.self, from: Data(message.utf8)), message)
        }
        for request in [
            #"{"type":"capture.start"}"#,
            #"{"type":"capture.start","kind":"meeting"}"#,
            #"{"type":"capture.start","kind":"unknown"}"#,
            #"{"type":"hotwords.add","term":"Fixture"}"#,
            #"{"type":"hotwords.remove","term":"Fixture"}"#,
            #"{"type":"hotwords.restore","term":"Fixture"}"#,
            #"{"type":"meeting.summary.retry","id":"m1"}"#,
            #"{"type":"record.delete","kind":"meeting","id":"m1"}"#,
        ] {
            XCTAssertThrowsError(try JSONDecoder().decode(AppMessage.self, from: Data(request.utf8)), request)
        }
    }
}

extension ContractTests {
    func testListeningStateRoundTripsAndClearsWithoutAnAudioEvent() throws {
        var state = CoreState.initial
        state.capture = .on
        state.wakeID = "w1"
        state.requestHeard = true
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let snapshot = CoreMessage.snapshot(state: state, transcript: nil, tasks: [])
        guard
            case .snapshot(let restored, _, _) = try decoder.decode(
                CoreMessage.self, from: encoder.encode(snapshot))
        else {
            return XCTFail("Lost snapshot")
        }
        XCTAssertEqual(restored.wakeID, "w1")
        XCTAssertEqual(restored.requestHeard, true)
        state.wakeID = nil
        state.requestHeard = nil
        let cleared = try decoder.decode(CoreState.self, from: encoder.encode(state))
        XCTAssertNil(cleared.wakeID)
        XCTAssertNil(cleared.requestHeard)
    }

    func testWakeAndOptionalDispatchAssociationRoundTrip() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        let wake = try decoder.decode(
            CoreMessage.self, from: encoder.encode(CoreMessage.wake(id: "w1")))
        guard case .wake("w1", [], nil) = wake else { return XCTFail("Lost wake identity") }
        let next = try encoder.encode(CoreMessage.wake(id: "w2", pendingWakeIDs: ["w1"], captureID: "capture"))
        guard case .wake("w2", ["w1"], "capture") = try decoder.decode(CoreMessage.self, from: next) else {
            return XCTFail("Lost an overlapping wake")
        }
        for id in [nil, "w1"] as [String?] {
            let data = try encoder.encode(CoreMessage.cue(.dispatch, taskId: "t1", wakeID: id))
            let decoded = try decoder.decode(CoreMessage.self, from: data)
            guard case .cue(.dispatch, "t1", let wakeID) = decoded else {
                return XCTFail("Lost cue")
            }
            XCTAssertEqual(wakeID, id)
            if id == nil {
                XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("wakeID"))
            }
        }
    }

    // MARK: Local record deletion and saved device metadata

    func testLocalDeleteEventRoundTripsOnTheOrdinaryConnection() throws {
        let data = try JSONEncoder().encode(CoreMessage.recordRemoved(id: "t1"))
        guard
            case .recordRemoved("t1") = try JSONDecoder().decode(
                CoreMessage.self, from: data)
        else { return XCTFail("Expected the committed local deletion") }
    }

    func testTaskSnapshotOmitsRemoteFieldsWhenEmpty() throws {
        var task = TaskSnapshot(
            id: "t1", seq: 1, origin: .user, kind: .code, title: "Fixture", dispatchText: "", status: .running,
            startedAt: 1)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(task)) as? [String: Any])
        XCTAssertNil(object["remote"])
        XCTAssertNil(object["source"])
        task.remote = TaskRemoteSnapshot(deviceId: "r", deviceName: "Runner Mac", phase: "running")
        task.source = RecordSource(deviceId: "o", deviceName: "Desk Mac")
        object = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(task)) as? [String: Any])
        XCTAssertEqual((object["source"] as? [String: Any])?["replica"] as? Bool, true)
        XCTAssertEqual(try JSONDecoder().decode(TaskSnapshot.self, from: JSONEncoder().encode(task)), task)
    }

    // MARK: Problem codes (PX). Old text fields are unchanged; codes ride beside them.

    func testProblemEncodesCodeAndParamsButNeverItsSentence() throws {
        let problem = CoreProblem(
            "speech.retrying", ["reason": "socket_closed", "seconds": "4", "attempt": "3"],
            text: "语音识别连接中断，4 秒后重试（3/10）")
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(problem)) as! [String: Any]
        XCTAssertEqual(Set(object.keys), ["code", "params"])
        XCTAssertEqual(object["params"] as? [String: String], problem.params)
        let bare =
            try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(CoreProblem("cloud.reconnecting", text: "x"))) as! [String: Any]
        XCTAssertEqual(Set(bare.keys), ["code"], "empty params and no previous flag are left out")
        let carried =
            try JSONSerialization.jsonObject(
                with: JSONEncoder().encode(problem.carriedOver)) as! [String: Any]
        XCTAssertEqual(carried["previous"] as? Bool, true)
        let decoded = try JSONDecoder().decode(CoreProblem.self, from: Data(#"{"code":"detect.failed"}"#.utf8))
        XCTAssertEqual(decoded.params, [:])
        XCTAssertEqual(decoded.legacyText, "")
    }

    /// An older App decodes `CoreState` with the default decoder and reads only `error`, which must
    /// stay the joined Chinese text; a newer App reads `problems` in the same order.
    func testStateCarriesProblemsBesideTheUnchangedError() throws {
        var state = CoreState.initial
        state.error = "OpenHoot 云端连接已中断，正在重连；约 3 秒音频未能恢复，请补充遗漏内容"
        state.problems = [
            CoreProblem("cloud.reconnecting", text: "OpenHoot 云端连接已中断，正在重连"),
            CoreProblem("speech.audio_lost", ["seconds": "3"], text: "约 3 秒音频未能恢复，请补充遗漏内容"),
        ]
        let object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(state)) as! [String: Any]
        XCTAssertEqual(object["error"] as? String, state.error)
        XCTAssertEqual(
            (object["problems"] as? [[String: Any]])?.map { $0["code"] as? String },
            ["cloud.reconnecting", "speech.audio_lost"])
        let decoded = try JSONDecoder().decode(CoreState.self, from: JSONEncoder().encode(state))
        XCTAssertEqual(decoded.problems.map(\.code), ["cloud.reconnecting", "speech.audio_lost"])
        XCTAssertEqual(decoded.error, state.error)

        let quiet = try JSONSerialization.jsonObject(with: JSONEncoder().encode(CoreState.initial)) as! [String: Any]
        XCTAssertNil(quiet["problems"], "no notice, no key")
        XCTAssertTrue(quiet["error"] is NSNull)

        struct OlderAppState: Decodable {
            let capture: String
            let error: String?
        }
        XCTAssertEqual(
            try JSONDecoder().decode(OlderAppState.self, from: JSONEncoder().encode(state)).error, state.error)
    }

    func testTaskAndPageProblemsAreOptionalBesideTheirText() throws {
        var task = TaskSnapshot(
            id: "t1", seq: 1, origin: .user, kind: .code, title: "Fix", dispatchText: "正在Fix",
            status: .failed, summary: "任务做到一半时 OpenHoot 退出了，请先确认已完成的操作再继续。", startedAt: 1,
            resultError: "结果展示未能完成，原始结果已保留。")
        let plain = try JSONSerialization.jsonObject(with: JSONEncoder().encode(task)) as! [String: Any]
        for key in ["summaryProblem", "resultProblem", "dispatchProblem"] { XCTAssertNil(plain[key], key) }
        task.summaryProblem = CoreProblem("task.interrupted", text: task.summary!)
        task.resultProblem = CoreProblem("result.routing_failed", text: task.resultError!)
        task.dispatchProblem = CoreProblem("task.starting", ["title": "Fix"], text: task.dispatchText)
        let coded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(task)) as! [String: Any]
        XCTAssertEqual(coded["summary"] as? String, "任务做到一半时 OpenHoot 退出了，请先确认已完成的操作再继续。")
        XCTAssertEqual((coded["summaryProblem"] as? [String: Any])?["code"] as? String, "task.interrupted")
        XCTAssertEqual((coded["dispatchProblem"] as? [String: Any])?["params"] as? [String: String], ["title": "Fix"])
        XCTAssertEqual(
            try JSONDecoder().decode(TaskSnapshot.self, from: JSONEncoder().encode(task)).resultProblem?.code,
            "result.routing_failed")

        var page = ResultPage(
            taskID: "t1", revision: 1, attempt: UUID(), status: .failed, html: "", error: "页面生成已取消，任务结果已保留。")
        page.problem = CoreProblem("page.cancelled", text: page.error!)
        let pageObject = try JSONSerialization.jsonObject(with: JSONEncoder().encode(page)) as! [String: Any]
        XCTAssertEqual(pageObject["error"] as? String, "页面生成已取消，任务结果已保留。")
        XCTAssertEqual((pageObject["problem"] as? [String: Any])?["code"] as? String, "page.cancelled")
        XCTAssertNil(pageObject["storageProblem"])
    }
}
