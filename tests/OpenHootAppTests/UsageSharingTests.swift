import Foundation
import SwiftUI
import Synchronization
import Testing

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootTelemetry
@testable import OpenHootViews

@MainActor
private final class EventSink: UsageTransport {
    var events: [[String: Any]] = []
    var cancellations = 0
    func send(_ data: Data) { events.append(try! JSONSerialization.jsonObject(with: data) as! [String: Any]) }
    func cancel() { cancellations += 1 }
}

private final class UsageProtocol: URLProtocol, @unchecked Sendable {
    static let requests = Mutex<[URLRequest]>([])
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(url: request.url!, statusCode: 204, httpVersion: nil, headerFields: nil)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@MainActor @Suite
struct UsageSharingTests {
    static func previewSharing(defaults: UserDefaults) throws -> UsageSharing {
        UsageSharing(info: try Self().runtime(), defaults: defaults) { EventSink() }
    }

    private func runtime(
        _ channel: ReleaseChannel? = .preview, environment: BuildEnvironment? = nil,
        runtime: BuildEnvironment? = nil, dirty: Bool = false
    ) throws -> RuntimeInfo {
        let buildEnvironment = environment ?? (channel == .stable ? .prod : .preview)
        let values: [String: Any] = [
            "schemaVersion": 1, "buildId": UUID().uuidString.lowercased(), "version": "2026.12.1",
            "buildNumber": "429", "commitSha": String(repeating: "a", count: 40), "dirty": dirty,
            "builtAt": "2026-12-14T00:00:00.000Z", "buildEnvironment": buildEnvironment.rawValue,
            "releaseChannel": channel?.rawValue as Any? ?? NSNull(),
        ]
        let data = try JSONSerialization.data(withJSONObject: values)
        return RuntimeInfo(
            environment: runtime ?? buildEnvironment, platform: .desktop, os: .macos, arch: .arm64,
            build: try JSONDecoder().decode(BuildInfo.self, from: data))
    }

    @Test(arguments: [ReleaseChannel.preview, .stable])
    func firstSetupPreselectsSharingWithoutEnablingIt(_ channel: ReleaseChannel) throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sink = EventSink()
        let info = try runtime(channel)
        let sharing = UsageSharing(info: info, defaults: defaults) { sink }
        sharing.start(sessionID: "setup", previousSessionID: nil)
        #expect(sharing.onboardingDefault && !sharing.enabled)
        #expect(sink.events.isEmpty)
        sharing.rememberOnboardingChoice(false)
        let resumed = UsageSharing(info: info, defaults: defaults) { sink }
        resumed.start(sessionID: "resumed", previousSessionID: "setup")
        #expect(!resumed.onboardingDefault && !resumed.enabled)
        resumed.rememberOnboardingChoice(true)
        #expect(resumed.onboardingDefault && !resumed.enabled && sink.events.isEmpty)
        resumed.setEnabled(false)

        AppPreferences.completeOnboarding(in: defaults)
        let existing = UsageSharing(info: info, defaults: defaults) { sink }
        #expect(!existing.onboardingDefault && !existing.enabled)
        existing.setEnabled(true)
        let restored = UsageSharing(info: info, defaults: defaults) { sink }
        #expect(restored.onboardingDefault && restored.enabled)
        restored.setEnabled(false)
        #expect(!restored.onboardingDefault)
    }

    @Test func releasesRequireFreshConsentAndNeverReplayAcrossGrants() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: "voice.telemetryEnabled")
        let sink = EventSink()
        let tally = OpenHootInputTally(defaults: defaults)
        let sharing = UsageSharing(info: try runtime(), defaults: defaults) { sink }
        sharing.onChange = { tally.onUsage = $0 }
        sharing.start(sessionID: "session", previousSessionID: nil)
        #expect(tally.beginAttempt() == nil)
        sharing.record(.request(handled: true))
        #expect(!sharing.enabled && sharing.available && sink.events.isEmpty)
        sharing.setEnabled(true)
        let id = try #require(sink.events.first?["id"] as? String)
        #expect(UUID(uuidString: id) != nil)
        #expect(sink.events.first?["first"] as? Bool == true)
        let attempt = try #require(tally.beginAttempt())
        attempt.finish(.inserted, recognitionMS: 45, polishMS: 22)
        attempt.finish(.cancelled)
        #expect(sink.events.count == 2)
        #expect(sink.events.last?["first_delivery"] as? Bool == true)
        #expect(sink.events.last?["recognition_ms"] as? Int == 45)
        #expect(sink.events.last?["polish_ms"] as? Int == 22)
        let restored = UsageSharing(info: try runtime(.stable), defaults: defaults) { sink }
        restored.onChange = { tally.onUsage = $0 }
        restored.start(sessionID: "new-session", previousSessionID: "unrelated-session")
        restored.crash(periodStarted: .distantPast)
        #expect(sink.events.count == 3)
        #expect(sink.events.last?["first"] as? Bool == false)
        #expect(sink.events.last?["release_channel"] as? String == "stable")
        tally.beginAttempt()?.finish(.copied)
        #expect(sink.events.last?["id"] as? String == id)
        #expect(sink.events.last?["first_delivery"] as? Bool == false)
        let pending = try #require(tally.beginAttempt())
        restored.setEnabled(false)
        #expect(sink.cancellations == 1)
        restored.record(.request(handled: false))
        #expect(tally.beginAttempt() == nil)
        #expect(!UsageSharing(info: try runtime(), defaults: defaults, makeTransport: { sink }).enabled)
        restored.setEnabled(true)
        pending.finish(.copied)
        #expect(sink.events.count == 5)
        #expect(sink.events.last?["id"] as? String == id)
        #expect(sink.events.last?["first"] as? Bool == false)
        tally.beginAttempt()?.finish(.copied)
        #expect(sink.events.count == 6)
        #expect(sink.events.last?["first_delivery"] as? Bool == false)
    }

    @Test func anInstallationKeepsItsIDAcrossRestartsWithoutReplayingActivity() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sink = EventSink()
        let info = try runtime(.stable)
        let first = UsageSharing(info: info, defaults: defaults) { sink }
        first.start(sessionID: "initial", previousSessionID: nil)
        let bytes = try #require(defaults.data(forKey: "openhoot.usageSharing.v1"))
        let local = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        let id = try #require((local["id"] as? String)?.lowercased())
        #expect(UUID(uuidString: id) != nil && !first.enabled && sink.events.isEmpty)
        first.setEnabled(true)
        first.setEnabled(false)
        var connections = 0
        let next = UsageSharing(info: info, defaults: defaults) {
            connections += 1
            return sink
        }
        next.start(sessionID: "while-off", previousSessionID: "initial")
        next.record(.onboarding(modelReady: true))
        next.record(.modelImport(polish: false, result: .success))
        next.record(.request(handled: true))
        next.record(.task(.done, failure: nil))
        next.record(.dictation(.copied, recognitionMS: 10, polishMS: 2, polishFailed: false))
        next.crash(periodStarted: Date())
        #expect(!next.enabled && connections == 0 && sink.events.count == 1)
        next.setEnabled(true)
        next.record(.dictation(.inserted, recognitionMS: nil, polishMS: nil, polishFailed: false))
        #expect(connections == 1 && sink.events.count == 3)
        #expect(sink.events.allSatisfy { $0["id"] as? String == id })
        #expect(sink.events[1]["first"] as? Bool == false)
        #expect(sink.events[2]["first_delivery"] as? Bool == true)
    }

    @Test func upgradingKeepsTheExistingIDAndRejectsLateTaskAndModelEvents() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let id = UUID().uuidString
        let legacy: [String: Any] = ["id": id, "since": 1, "delivered": true]
        defaults.set(try JSONSerialization.data(withJSONObject: legacy), forKey: "openhoot.usageSharing.v1")
        let sink = EventSink()
        let sharing = UsageSharing(info: try runtime(), defaults: defaults) { sink }
        let model = ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: false, notchWidth: 184, rowHeight: 32, topInset: 6,
                centerX: 720, topY: 900, screenWidth: 1440))
        sharing.onChange = { model.onTaskUsage = $0 }
        sharing.start(sessionID: "upgrade", previousSessionID: nil)
        let previous = try #require(model.onTaskUsage)
        model.apply(.wake(id: "private-wake"))
        model.apply(.cue(.dispatch, taskId: "private-id", wakeID: "private-wake"))
        sharing.setEnabled(false)
        model.apply(.wake(id: "while-off"))
        sharing.setEnabled(true)
        previous(.modelImport(polish: true, result: .failed))
        for wake in ["private-wake", "while-off"] {
            model.apply(.openHootTaskEnded(wakeID: wake, dispatched: true))
        }
        var task = TaskSnapshot(
            id: "private-id", seq: 1, origin: .user, kind: .code, title: "private-title",
            dispatchText: "private-speech", status: .done, startedAt: 3)
        task.session = .init(executor: "codex", id: "private-session")
        model.apply(.task(task))
        #expect(sink.events.count == 2)
        model.apply(.wake(id: "private-new"))
        model.apply(.openHootTaskEnded(wakeID: "private-new", dispatched: true))
        #expect(sink.events.count == 3)
        #expect(sink.events.last?["result"] as? String == "handled")
        #expect(sink.events.allSatisfy { $0["id"] as? String == id.lowercased() })
        #expect(!String(describing: sink.events).contains("private"))
    }

    @Test func anUncleanExitOnlyCountsForTheSessionSharingAtExit() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        let home = FileManager.default.temporaryDirectory.appending(path: suite)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: home)
        }
        let sink = EventSink()
        let info = try runtime()
        let marker = SessionSentinel(home: home, now: { Date(timeIntervalSince1970: 10) })
        func launch(_ id: String) -> UsageSharing {
            let previous = marker.begin(appSessionID: id, version: nil)
            let sharing = UsageSharing(info: info, defaults: defaults) { sink }
            sharing.start(sessionID: id, previousSessionID: previous?.appSessionID)
            return sharing
        }
        _ = launch("before-consent")
        let first = launch("opt-in-session")
        first.setEnabled(true)
        #expect(sink.events.count == 1)
        let restored = launch("restored")
        restored.start(sessionID: "restored", previousSessionID: "opt-in-session")
        #expect(
            sink.events.compactMap { $0["event"] as? String } == [
                "app_launched", "app_launched", "app_unclean_exit_detected",
            ])
        #expect(!String(describing: sink.events).contains("opt-in-session"))
        marker.end()
        let clean = launch("clean-restart")
        #expect(sink.events.count == 4)
        clean.setEnabled(false)
        let afterRevocation = launch("after-revocation")
        afterRevocation.setEnabled(true)
        #expect(sink.events.count == 5)
        #expect(sink.events.last?["first"] as? Bool == false)
        #expect(sink.events.first?["id"] as? String == sink.events.last?["id"] as? String)
    }

    @Test func developmentCIAndMismatchedBuildsCannotShare() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sink = EventSink()
        UsageSharing(info: try runtime(.stable), defaults: defaults, makeTransport: { sink }).setEnabled(true)
        let unsupported: [RuntimeInfo?] = try [
            nil, runtime(nil), runtime(nil, environment: .dev), runtime(.stable, environment: .preview),
            runtime(.preview, runtime: .dev), runtime(.preview, dirty: true),
        ]
        for info in unsupported {
            let sharing = UsageSharing(info: info, defaults: defaults) {
                Issue.record("A connection was created")
                return sink
            }
            sharing.start(sessionID: "session", previousSessionID: nil)
            sharing.setEnabled(true)
            sharing.record(.crash)
            #expect(!sharing.available && !sharing.enabled && !sharing.onboardingDefault)
        }
        #expect(sink.events.count == 1)
    }

    @Test func macPayloadsMatchTheWebsiteContract() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sink = EventSink()
        let sharing = UsageSharing(info: try runtime(), defaults: defaults) { sink }
        sharing.start(sessionID: "private-session", previousSessionID: nil)
        sharing.setEnabled(true)
        sharing.record(.onboarding(modelReady: true))
        sharing.record(.modelImport(polish: false, result: .success))
        sharing.record(.modelImport(polish: true, result: .failed))
        sharing.record(.dictation(.copied, recognitionMS: 123, polishMS: 3, polishFailed: false))
        sharing.record(.dictation(.recognitionFailed, recognitionMS: -1, polishMS: nil, polishFailed: false))
        var activity = OpenHootTaskActivity()
        activity.onUsage = sharing.record
        activity.requestStarted("private", pendingWakeIDs: [])
        for _ in 0..<2 { activity.requestEnded("private", handled: true) }
        var task = TaskSnapshot(
            id: "private", seq: 1, origin: .user, kind: .research, title: "private", dispatchText: "private",
            status: .running, startedAt: 1)
        activity.replaceLive([task])
        activity.dispatch(task.id, live: task, archived: nil)
        task.status = .failed
        task.summaryProblem = CoreProblem("executor.timed_out", ["detail": "private"], text: "private")
        activity.updateLive(task)
        activity.updateArchive(task)
        activity.replaceLive([task])
        activity.dispatch(task.id, live: task, archived: nil)
        activity.updateLive(task)
        task.status = .running
        activity.updateLive(task)
        task.status = .done
        activity.updateLive(task)
        activity.updateArchive(task)
        sharing.crash(periodStarted: Date())
        let next = UsageSharing(info: try runtime(), defaults: defaults) { sink }
        next.start(sessionID: "next-session", previousSessionID: "private-session")
        try #require(sink.events.count == 12)
        let launch = sink.events.remove(at: sink.events.count - 2)
        #expect(launch["event"] as? String == "app_launched")
        let file = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "fixtures/usage-events.json")
        let fixtures = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [[String: Any]])
        let id = try #require(sink.events.first?["id"] as? String)
        let expected = fixtures.map { fields in
            fields.merging(["id": id, "app_version": "2026.12.1", "build_number": "429", "release_channel": "preview"])
            { $1 }
        }
        #expect((sink.events as NSArray).isEqual(to: expected))
    }

    @Test func archivedOutcomesCountOnlyAfterTheLiveCopyClears() {
        var activity = OpenHootTaskActivity()
        var events: [UsageEvent] = []
        activity.onUsage = { events.append($0) }
        var task = TaskSnapshot(
            id: "private", seq: 1, origin: .user, kind: .code,
            title: "private", dispatchText: "private", status: .running, startedAt: 0)
        activity.dispatch(task.id, live: task, archived: nil)
        var archived = task
        archived.status = .done
        activity.updateArchive(archived)
        activity.replaceLive([task])
        #expect(events.isEmpty)
        activity.clearLive([task.id])
        activity.replaceLive([])
        activity.updateArchive(archived)
        #expect(events == [.task(.done, failure: nil)])
        task.kind = .answer
        activity.dispatch(task.id, live: task, archived: nil)
        task.status = .done
        activity.updateLive(task)
        #expect(events.count == 1)
    }

    @Test func switchStartsOffAndCanBeOperatedWithAccessibility() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let sink = EventSink()
        let sharing = UsageSharing(info: try runtime(), defaults: defaults) { sink }
        let host = NSHostingView(
            rootView: UsageSharingRow(sharing: sharing)
                .frame(width: 420).environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize), styleMask: [.titled],
            backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let control = try #require(accessibilityNode("usage.sharing", in: host))
        let value: Any? = control.accessibilityValue?()
        #expect((value as? NSNumber)?.boolValue == false)
        #expect(control.accessibilityRole?() == .checkBox)
        #expect(control.accessibilityPerformPress?() == true)
        #expect(sharing.enabled && sink.events.count == 1)
        host.layoutSubtreeIfNeeded()
        let enabled = try #require(accessibilityNode("usage.sharing", in: host))
        #expect(enabled.accessibilityPerformPress?() == true)
        #expect(!sharing.enabled && sink.cancellations == 1)
    }

    @Test func transportOnlyPostsToOpenHoot() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [UsageProtocol.self]
        let connection = UsageConnection(configuration: config)
        defer { connection.cancel() }
        connection.send(Data("{}".utf8))
        let until = ContinuousClock.now + .milliseconds(400)
        while UsageProtocol.requests.withLock({ $0.isEmpty }), ContinuousClock.now < until {
            try await Task.sleep(for: .milliseconds(2))
        }
        let request = try #require(UsageProtocol.requests.withLock { $0.first })
        #expect(request.url?.absoluteString == "https://openhoot.ai/api/analytics")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    }
}
