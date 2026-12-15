import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

/// An explicit grant in this version only. Older analytics preferences never enable sharing.
@MainActor @Observable
package final class UsageSharing {
    private static let key = "openhoot.usageSharing.v1"
    private struct Consent: Codable {
        let id: UUID
        let since: Date
        var delivered = false
        // Matches the local exit marker only. Never included in a usage event.
        var lastSessionID: String?
    }

    private let defaults: UserDefaults
    private let build: BuildInfo?
    private let makeTransport: () -> any UsageTransport
    private var consent: Consent?
    private var sessionID: String?
    @ObservationIgnored private var transport: (any UsageTransport)?
    @ObservationIgnored package var onChange: ((UsageListener?) -> Void)?

    package var available: Bool { build != nil }
    package var enabled: Bool { consent != nil }

    package convenience init() {
        self.init(info: DesktopRuntime.info, defaults: .standard, makeTransport: { UsageConnection() })
    }

    init(info: RuntimeInfo?, defaults: UserDefaults, makeTransport: @escaping () -> any UsageTransport) {
        self.defaults = defaults
        self.makeTransport = makeTransport
        guard let info, info.platform == .desktop, info.os == .macos,
            let build = info.build, build.dirty == false, info.environment == build.buildEnvironment,
            let channel = build.releaseChannel,
            info.environment == (channel == .stable ? .prod : .preview),
            let version = build.version, version.wholeMatch(of: /[0-9]{1,5}\.[0-9]{1,5}\.[0-9]{1,8}/) != nil,
            let number = build.buildNumber, number.wholeMatch(of: /[1-9][0-9]{0,9}/) != nil
        else {
            self.build = nil
            return
        }
        self.build = build
        if let data = defaults.data(forKey: Self.key) {
            consent = try? JSONDecoder().decode(Consent.self, from: data)
        }
    }

    package func start(sessionID: String, previousSessionID: String?) {
        guard self.sessionID == nil else { return }
        self.sessionID = sessionID
        guard let consent else { return }
        // The user can grant consent halfway through the session that left the marker.
        let unclean = previousSessionID != nil && previousSessionID == consent.lastSessionID
        begin(first: false)
        if unclean { record(.uncleanExit) }
    }

    package func setEnabled(_ value: Bool) {
        guard available, value != enabled else { return }
        if value {
            consent = Consent(id: UUID(), since: Date())
            begin(first: true)
        } else {
            consent = nil
            defaults.removeObject(forKey: Self.key)
            transport?.cancel()
            transport = nil
            onChange?(nil)
        }
    }

    private func save() {
        if let consent, let data = try? JSONEncoder().encode(consent) {
            defaults.set(data, forKey: Self.key)
        }
    }

    private func begin(first: Bool) {
        consent?.lastSessionID = sessionID
        save()
        guard let consent else { return }
        transport = makeTransport()
        // A completion from before opt-in or from a previous grant cannot use the new identifier.
        onChange? { [weak self, id = consent.id] event in
            guard let self, self.consent?.id == id else { return }
            self.record(event)
        }
        record(.launch(first: first, onboarding: !AppPreferences.onboardingCompleted(in: defaults)))
    }

    package func crash(periodStarted: Date) {
        guard let consent, periodStarted >= consent.since else { return }
        record(.crash)
    }

    package func record(_ event: UsageEvent) {
        guard let grant = consent, let transport, let build,
            let version = build.version, let number = build.buildNumber, let channel = build.releaseChannel
        else { return }
        var fields: [String: Any] = [
            "id": grant.id.uuidString.lowercased(), "release_channel": channel.rawValue,
            "app_version": version, "build_number": number,
        ]
        switch event {
        case .launch(let first, let onboarding):
            fields["event"] = "app_launched"
            fields["first"] = first
            fields["setup"] = onboarding ? "onboarding" : "ready"
        case .onboarding(let ready):
            fields["event"] = "onboarding_completed"
            fields["result"] = ready ? "ready" : "deferred"
        case .modelImport(let polish, let result):
            fields["event"] = "model_import_finished"
            fields["model_type"] = polish ? "polish" : "speech"
            fields["result"] = result.rawValue
        case .dictation(let outcome, let recognition, let polish, let fallback):
            fields["event"] = "openhoot_input_finished"
            fields["result"] = outcome.rawValue
            if let recognition, (0...3_600_000).contains(recognition) { fields["recognition_ms"] = recognition }
            if let polish, (0...3_600_000).contains(polish) { fields["polish_ms"] = polish }
            fields["polish_failed"] = fallback
            let first = !grant.delivered && (outcome == .inserted || outcome == .copied)
            fields["first_delivery"] = first
            if first {
                consent?.delivered = true
                save()
            }
        case .request(let handled):
            fields["event"] = "openhoot_task_used"
            fields["result"] = handled ? "handled" : "no_action"
        case .task(let result, let failure):
            fields["event"] = "openhoot_task_finished"
            fields["result"] = result.rawValue
            fields["failure"] = failure?.rawValue ?? "none"
        case .crash: fields["event"] = "app_crash_reported"
        case .uncleanExit: fields["event"] = "app_unclean_exit_detected"
        }
        guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return }
        transport.send(data)
    }
}

@MainActor
protocol UsageTransport {
    func send(_ data: Data)
    func cancel()
}

/// One ephemeral connection per grant. No disk queue, retry loop, shared credentials or redirects.
@MainActor
final class UsageConnection: UsageTransport {
    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    private let session: URLSession

    init(configuration: URLSessionConfiguration = .ephemeral) {
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForResource = 5
        session = URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }

    func send(_ data: Data) {
        var request = URLRequest(url: URL(string: "https://openhoot.ai/api/analytics")!)
        request.httpMethod = "POST"
        request.httpBody = data
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("OpenHoot", forHTTPHeaderField: "User-Agent")
        session.dataTask(with: request) { _, response, error in
            if (error as? URLError)?.code == .cancelled { return }
            guard error == nil, (response as? HTTPURLResponse)?.statusCode == 204 else {
                // Do not log the request, response, identifiers or network error text.
                FileHandle.standardError.write(Data("OpenHoot usage event was not delivered.\n".utf8))
                return
            }
        }.resume()
    }

    func cancel() { session.invalidateAndCancel() }
}
