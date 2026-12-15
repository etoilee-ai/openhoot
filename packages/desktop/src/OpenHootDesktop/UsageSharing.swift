import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

/// Only a saved choice in this version enables sharing at launch.
@MainActor @Observable
package final class UsageSharing {
    private static let key = "openhoot.usageSharing.v1"
    private static let draftOffKey = "openhoot.usageSharingDraftOff"

    /// Existing enabled installations already store id, since, delivered and lastSessionID.
    /// Clearing since stops reporting. Keep the same ID and remember the first delivery.
    private struct Installation: Codable {
        let id: UUID
        var since: Date?
        var delivered = false
        var lastSessionID: String?
        // Older records always represented an active grant. Absence of this flag means returning.
        var firstLaunchPending: Bool?
    }

    private let defaults: UserDefaults
    private let build: BuildInfo?
    private let makeTransport: () -> any UsageTransport
    private var installation: Installation?
    /// Local only. A late callback from a previous grant must not report after re-enabling.
    @ObservationIgnored private var grantGeneration = 0
    private var sessionID: String?
    @ObservationIgnored private var transport: (any UsageTransport)?
    @ObservationIgnored package var onChange: ((UsageListener?) -> Void)?

    package var available: Bool { build != nil }
    package var enabled: Bool { installation?.since != nil }

    /// The first-run checkbox is only a draft. An upgrade keeps the existing setting.
    package var onboardingDefault: Bool {
        enabled
            || (available && !AppPreferences.onboardingCompleted(in: defaults)
                && !defaults.bool(forKey: Self.draftOffKey))
    }

    /// Remember an unchecked box across a quit or permission restart. A draft never opts in.
    package func rememberOnboardingChoice(_ checked: Bool) {
        guard available, !AppPreferences.onboardingCompleted(in: defaults) else { return }
        if checked {
            defaults.removeObject(forKey: Self.draftOffKey)
        } else {
            defaults.set(true, forKey: Self.draftOffKey)
        }
    }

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
        if let data = defaults.data(forKey: Self.key),
            let saved = try? JSONDecoder().decode(Installation.self, from: data)
        {
            installation = saved
        } else {
            installation = Installation(id: UUID(), firstLaunchPending: true)
            save()
        }
    }

    package func start(sessionID: String, previousSessionID: String?) {
        guard self.sessionID == nil else { return }
        self.sessionID = sessionID
        guard enabled else { return }
        let unclean = previousSessionID != nil && previousSessionID == installation?.lastSessionID
        begin(first: false)
        if unclean { record(.uncleanExit) }
    }

    package func setEnabled(_ value: Bool) {
        guard available else { return }
        defaults.removeObject(forKey: Self.draftOffKey)
        guard value != enabled else { return }
        grantGeneration += 1
        if value {
            let first = installation?.firstLaunchPending == true
            installation?.firstLaunchPending = false
            installation?.since = Date()
            begin(first: first)
        } else {
            installation?.since = nil
            installation?.lastSessionID = nil
            save()
            transport?.cancel()
            transport = nil
            onChange?(nil)
        }
    }

    private func save() {
        if let installation, let data = try? JSONEncoder().encode(installation) {
            defaults.set(data, forKey: Self.key)
        }
    }

    private func begin(first: Bool) {
        guard enabled else { return }
        installation?.lastSessionID = sessionID
        save()
        transport = makeTransport()
        onChange? { [weak self, generation = grantGeneration] event in
            guard let self, generation == self.grantGeneration else { return }
            self.record(event)
        }
        record(.launch(first: first, onboarding: !AppPreferences.onboardingCompleted(in: defaults)))
    }

    package func crash(periodStarted: Date) {
        guard let since = installation?.since, periodStarted >= since else { return }
        record(.crash)
    }

    package func record(_ event: UsageEvent) {
        guard let installation, installation.since != nil, let transport, let build,
            let version = build.version, let number = build.buildNumber, let channel = build.releaseChannel
        else { return }
        var fields: [String: Any] = [
            "id": installation.id.uuidString.lowercased(), "release_channel": channel.rawValue,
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
            let first = !installation.delivered && (outcome == .inserted || outcome == .copied)
            fields["first_delivery"] = first
            if first {
                self.installation?.delivered = true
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
