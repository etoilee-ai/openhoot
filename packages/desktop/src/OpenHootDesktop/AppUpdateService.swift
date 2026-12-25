import Foundation
import OpenHootInterface
import Sparkle

@MainActor
package final class AppUpdateService {
    package let updates: AppUpdates
    private var updater: SPUUpdater?

    package init() {
        let info = Bundle.main.infoDictionary ?? [:]
        let name = info["CFBundleShortVersionString"] as? String ?? ""
        let build = info["CFBundleVersion"] as? String ?? name
        let displayName = info["CFBundleDisplayName"] as? String ?? "OpenHoot"
        updates = AppUpdates(currentVersion: displayName + " " + AppUpdates.version(name, build: build))
    }

    static func configuredFeed(_ info: [String: Any]) -> String? {
        #if arch(arm64)
            let architecture = "arm64"
        #else
            let architecture = "x64"
        #endif
        let appcast: String
        switch (info["OpenHootEnvironment"] as? String, info["CFBundleIdentifier"] as? String) {
        case ("production", "ai.adastralab.openhoot"): appcast = "appcast.xml"
        case ("preview", DesktopLaunch.previewBundleID): appcast = "appcast-preview.xml"
        default: return nil
        }
        guard let key = info["SUPublicEDKey"] as? String, Data(base64Encoded: key)?.count == 32,
            let feed = info["SUFeedURL"] as? String, let url = URLComponents(string: feed),
            url.scheme == "https", url.host?.isEmpty == false, url.user == nil, url.password == nil,
            url.query == nil, url.fragment == nil, url.path.hasSuffix("/macos/\(architecture)/\(appcast)")
        else { return nil }
        return feed
    }

    package func start() {
        let bundle = Bundle.main
        guard updater == nil else { return }
        guard bundle.bundleURL.pathExtension == "app",
            let feed = Self.configuredFeed(bundle.infoDictionary ?? [:])
        else {
            updates.disable(AppText("此版本不检查更新", "This build does not check for updates"))
            return
        }
        guard NSClassFromString("SPUUpdater") != nil else {
            updates.disable(AppText("无法载入更新组件", "Could not load the updater"))
            return
        }
        let driver = AppUpdateDriver(updates, feed: feed)
        let updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: driver)
        do {
            try updater.start()
        } catch {
            updates.disable(AppText(error: error))
            return
        }
        self.updater = updater
        updates.onCheck = { [weak updater] in
            // An in-flight background check will deliver its result to the same model.
            if let updater, !updater.sessionInProgress { updater.checkForUpdates() }
        }
        if updater.automaticallyChecksForUpdates && !updater.sessionInProgress {
            updater.checkForUpdatesInBackground()
        }
    }
}

/// Sparkle owns validation, extraction and installation. Its silent and
/// user-initiated drivers offer different callbacks for the last step.
@MainActor
final class AppUpdateDriver: NSObject, SPUUserDriver, SPUUpdaterDelegate {
    private let updates: AppUpdates
    private var version = ""
    private var expected: UInt64 = 0
    private var received: UInt64 = 0

    private let feed: String

    init(_ updates: AppUpdates, feed: String) {
        self.updates = updates
        self.feed = feed
    }

    // Older previews shared the stable bundle's Sparkle defaults.
    // Keep the signed channel and privacy policy even on a previously configured Mac.
    func feedURLString(for updater: SPUUpdater) -> String? { feed }
    func allowedSystemProfileKeys(for updater: SPUUpdater) -> [String]? { [] }
    func updater(_ updater: SPUUpdater, shouldDownloadReleaseNotesForUpdate item: SUAppcastItem) -> Bool { false }

    private func label(_ item: SUAppcastItem) -> String {
        AppUpdates.version(item.displayVersionString, build: item.versionString)
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        version = label(item)
        updates.download(version)
    }

    func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
        immediateInstallationBlock install: @escaping () -> Void
    ) -> Bool {
        updates.ready(label(item), install: install)
        return true
    }

    func updater(_ updater: SPUUpdater, willScheduleUpdateCheckAfterDelay delay: TimeInterval) {
        // Computing the next check briefly counts as a session. Honor a click
        // that arrived during that interval once Sparkle has scheduled its timer.
        guard updates.phase == .checking else { return }
        Task { @MainActor [weak updater] in
            if let updater, self.updates.phase == .checking, !updater.sessionInProgress {
                updater.checkForUpdates()
            }
        }
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        guard let error = error as NSError? else { return }
        if error.domain == SUSparkleErrorDomain && error.code == SUError.noUpdateError.rawValue {
            finishWithoutUpdate(error)
        } else {
            updates.fail(AppText(error: error))
        }
    }

    func show(_ request: SPUUpdatePermissionRequest, reply: @escaping (SUUpdatePermissionResponse) -> Void) {
        reply(SUUpdatePermissionResponse(automaticUpdateChecks: true, sendSystemProfile: false))
    }

    func showUserInitiatedUpdateCheck(cancellation: @escaping () -> Void) {}

    func showUpdateFound(
        with appcastItem: SUAppcastItem, state: SPUUserUpdateState,
        reply: @escaping (SPUUserUpdateChoice) -> Void
    ) {
        version = label(appcastItem)
        if appcastItem.isInformationOnlyUpdate {
            updates.fail(AppText("请手动下载此版本", "This version requires a manual download"))
            reply(.dismiss)
        } else if state.stage == .installing {
            updates.ready(version) { reply(.install) }
        } else if !state.userInitiated {
            // A scheduled update which needs user consent (e.g. admin authorization)
            // must wait for a manual check. Sparkle retains any downloaded archive.
            updates.offer(version)
            reply(.dismiss)
        } else {
            updates.download(version)
            reply(.install)
        }
    }

    func showUpdateReleaseNotes(with downloadData: SPUDownloadData) {}
    func showUpdateReleaseNotesFailedToDownloadWithError(_ error: Error) {}

    // Sparkle reports the same result to the user driver and the cycle delegate.
    // Its recovery suggestion includes the release and the required macOS version.
    private func finishWithoutUpdate(_ error: NSError) {
        let reason = (error.userInfo[SPUNoUpdateFoundReasonKey] as? NSNumber)?.int32Value
        switch reason.flatMap(SPUNoUpdateFoundReason.init(rawValue:)) {
        case .systemIsTooOld, .systemIsTooNew, .hardwareDoesNotSupportARM64:
            updates.fail(AppText(verbatim: error.localizedRecoverySuggestion ?? error.localizedDescription))
        default:
            updates.finishChecking()
        }
    }

    func showUpdateNotFoundWithError(_ error: Error, acknowledgement: @escaping () -> Void) {
        finishWithoutUpdate(error as NSError)
        acknowledgement()
    }

    func showUpdaterError(_ error: Error, acknowledgement: @escaping () -> Void) {
        updates.fail(AppText(error: error))
        acknowledgement()
    }

    func showDownloadInitiated(cancellation: @escaping () -> Void) {
        expected = 0
        received = 0
        updates.download(version)
    }

    func showDownloadDidReceiveExpectedContentLength(_ expectedContentLength: UInt64) {
        expected = expectedContentLength
        received = 0
    }

    func showDownloadDidReceiveData(ofLength length: UInt64) {
        guard expected > 0 else { return }
        received += min(length, expected - received)
        updates.download(version, progress: Double(received) / Double(expected))
    }

    func showDownloadDidStartExtractingUpdate() { updates.download(version) }
    func showExtractionReceivedProgress(_ progress: Double) {}

    func showReady(toInstallAndRelaunch reply: @escaping (SPUUserUpdateChoice) -> Void) {
        updates.ready(version) { reply(.install) }
    }

    func showInstallingUpdate(
        withApplicationTerminated applicationTerminated: Bool,
        retryTerminatingApplication: @escaping () -> Void
    ) {}

    func showUpdateInstalledAndRelaunched(_ relaunched: Bool, acknowledgement: @escaping () -> Void) {
        acknowledgement()
    }

    func dismissUpdateInstallation() {}
}
