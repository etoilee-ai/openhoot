import Foundation
import OpenHootConnectorContracts
import OpenHootContracts
import XCTest

@testable import OpenHootDesktop

/// The browser checks are explicit opt-ins. None uses the desktop, the
/// person's Chrome profile, the microphone, a developer Keychain or a CLI agent.
@MainActor
final class VoiceBrowserTests: XCTestCase {
    private func device(_ mode: String) throws -> HeadlessChrome {
        let env = ProcessInfo.processInfo.environment
        guard env["OPENHOOT_BROWSER_CHECK"] == mode, env["CI"] == nil else {
            throw XCTSkip("Run the selected local browser check explicitly.")
        }
        let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "output/voice-browser").appending(path: UUID().uuidString)
        print("Browser measurements \(path.path)")
        return try HeadlessChrome(directory: path)
    }

    /// Explicitly opt in with OPENHOOT_BROWSER_CHECK=terra. Login opens the
    /// official browser flow. The profile is new, lives only in this test and
    /// is never persisted, printed or sent to the Chrome child.
    func testTerraWithIsolatedBrowser() async throws {
        let app = try device("terra")
        do {
            try await app.boot()
            app.trace("sign_in")
            let plan = try await VoiceTestAccount.signIn { app.trace("callback_received") }
            defer { plan.closeVoice() }
            let active = try await plan.session(forVoice: true)
            guard active.model.isTerra else { throw VoiceServiceError.terraUnavailable }
            if ProcessInfo.processInfo.environment["OPENHOOT_DUAL_PROBE"] == "1" {
                try await VoiceTestAccount.probeSockets(active)
            }
            app.trace("ready", ["model": active.model.slug])
            let model = try BrowserInference(plan: plan, app: app, session: active)
            var result: VoiceResponse.Event?
            let runner = VoiceHarness(
                model: model, computer: app,
                send: { response in
                    switch response.event {
                    case .completed, .failed, .cancelled: result = response.event
                    default: break
                    }
                }, invalidate: {}, observer: app)
            defer { runner.end() }
            runner.begin("isolated")
            let start = try await app.callVoiceTool(
                "inspect", arguments: [:], connection: XCTUnwrap(app.voiceGeneration))
            runner.sample(
                .init(
                    app: "Google Chrome", bundleID: "com.google.Chrome", window: "about:blank",
                    focused: nil, selection: nil), image: start.pictures.first?.data, time: Date())
            // The short Mandarin recording used in the local speech replay.
            let task =
                ProcessInfo.processInfo.environment["OPENHOOT_GAME_TRANSCRIPT"]
                ?? "在当前谷歌浏览器的空白页，找个二零四八网页游戏，用方向键玩到这局结束。告诉我得分。"
            app.trace("confirmed")
            runner.receive(
                .init(
                    .init(session: "isolated", turn: UUID(), revision: 1),
                    .input(text: task, draft: false, utterance: nil)))
            let deadline = ContinuousClock.now + .seconds(3000)
            while result == nil, ContinuousClock.now < deadline, app.arrows < 800 {
                try await Task.sleep(for: .milliseconds(40))
            }
            runner.end()
            guard let result else { throw VoiceServiceError.timeout }
            if app.visited {
                try await Task.sleep(for: .milliseconds(450))
                try await app.verify()
            }
            let completed: Bool
            let reported: Bool
            switch result {
            case .completed(let text):
                completed = true
                reported =
                    app.lastScore.map { score in
                        text.replacingOccurrences(of: ",", with: "").split(whereSeparator: { !$0.isNumber })
                            .contains(Substring(String(score)))
                    } ?? false
            case .failed(let message):
                completed = false
                reported = false
                app.trace("failed", ["category": Self.failureKind(message)])
            default:
                completed = false
                reported = false
            }
            app.trace(
                "finish",
                [
                    "actions": app.arrows, "changed": app.changed, "still": app.unchanged,
                    "discarded": app.discarded, "samples": app.samples, "completed": completed, "over": app.over,
                    "verifiedScore": app.lastScore ?? -1, "reportedScoreMatches": reported,
                ])
            XCTAssertTrue(app.visited)
            XCTAssertGreaterThan(app.changed, 0)
            XCTAssertEqual(app.arrows, app.changed + app.unchanged)
            XCTAssertTrue(completed)
            XCTAssertTrue(app.over)
            XCTAssertTrue(reported)
        } catch {
            await app.close()
            throw error
        }
        await app.close()
    }

    private static func failureKind(_ text: String) -> String {
        for e: VoiceServiceError in [
            .contextTooLong, .timeout, .invalidCall, .noAction, .stream, .disconnected, .incomplete, .unsupported,
            .callback, .cancelled, .identity, .scope, .models, .limit, .network, .rejected, .expired, .ineligible,
            .secureConnection, .requestFailed, .terraUnavailable, .unavailable, .signIn, .format, .capability,
        ] {
            if text == e.localizedDescription { return String(describing: e) }
        }
        return "other"
    }

    func testOfflineLoopThroughBrowserAndSocket() async throws {
        let app = try device("offline")
        do {
            try await app.boot()
            _ = try await app.open("signals")
            let images = try await VoiceFeedbackLoopTests.followMarkers(on: app, deadline: .seconds(12))
            XCTAssertEqual(app.arrows, 12)
            XCTAssertEqual(app.changed, app.arrows)
            XCTAssertEqual(app.discarded, 0)
            XCTAssertEqual(images.count, app.arrows + 1)
            XCTAssertGreaterThanOrEqual(app.samples, app.arrows * 2 + 1)
        } catch {
            await app.close()
            throw error
        }
        await app.close()
    }

    func testOfflineVideoAndInput() async throws {
        let app = try device("offline")
        do {
            try await app.boot()
            let view = try await app.open("fixture")
            let id = try XCTUnwrap(view.pictures.first?.view?.id)
            let generation = try XCTUnwrap(app.voiceGeneration)
            var args: [String: Any] = ["view": id, "region": "0,0,1000,1000", "direction": "LR"]
            do {
                _ = try await app.callVoiceTool("steer", arguments: args, connection: generation)
                XCTFail("Accepted a compound command")
            } catch is LocalToolError {}
            XCTAssertEqual(app.arrows, 0)
            args["direction"] = "L"
            let reply = try await app.callVoiceTool("steer", arguments: args, connection: generation)
            let follow = try XCTUnwrap(reply.pictures.first?.view)
            XCTAssertNotEqual(follow.id, id)
            XCTAssertEqual(follow.changed, true)
            do {
                _ = try await app.callVoiceTool("steer", arguments: args, connection: generation)
                XCTFail("A used view allowed more than one key")
            } catch is LocalToolError {}
            XCTAssertEqual(app.arrows, 1)
            let still = try await app.callVoiceTool(
                "steer", arguments: ["view": follow.id, "direction": "R"], connection: generation)
            XCTAssertEqual(still.pictures.first?.view?.changed, false)
            XCTAssertEqual(app.arrows, 2)
            XCTAssertEqual(app.changed, 1)
            XCTAssertEqual(app.unchanged, 1)
            XCTAssertGreaterThanOrEqual(app.samples, 5)
            let viewID = try XCTUnwrap(still.pictures.first?.view?.id)
            let destructive = try await app.clickFixture(id: viewID, x: 315, y: 120)
            XCTAssertFalse(destructive)
            let routine = try await app.clickFixture(id: viewID, x: 315, y: 40)
            XCTAssertTrue(routine)
        } catch {
            await app.close()
            throw error
        }
        await app.close()
    }
}
