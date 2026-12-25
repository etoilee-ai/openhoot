import Foundation
import OpenHootInterface
import Sparkle
import XCTest

@testable import OpenHootDesktop

@MainActor
final class AppUpdateTests: XCTestCase {
    func testOnlyConfiguredReleaseFeedsForThisArchitecture() {
        #if arch(arm64)
            let arch = "arm64"
            let other = "x64"
        #else
            let arch = "x64"
            let other = "arm64"
        #endif
        let feed = "https://updates.example.test/macos/\(arch)/appcast.xml"
        let previewFeed = "https://updates-dev.example.test/macos/\(arch)/appcast-preview.xml"
        let key = Data(repeating: 1, count: 32).base64EncodedString()
        var info = [
            "OpenHootEnvironment": "production", "CFBundleIdentifier": "ai.adastralab.openhoot",
            "SUPublicEDKey": key, "SUFeedURL": feed,
        ]
        XCTAssertEqual(AppUpdateService.configuredFeed(info), feed)
        info["SUFeedURL"] = previewFeed
        XCTAssertNil(AppUpdateService.configuredFeed(info))
        info["OpenHootEnvironment"] = "development"
        XCTAssertNil(AppUpdateService.configuredFeed(info))
        info["OpenHootEnvironment"] = "preview"
        XCTAssertNil(AppUpdateService.configuredFeed(info))
        info["CFBundleIdentifier"] = "ai.adastralab.openhoot.preview"
        XCTAssertEqual(AppUpdateService.configuredFeed(info), previewFeed)
        for badFeed in [
            feed,
            previewFeed.replacingOccurrences(of: arch, with: other),
            previewFeed.replacingOccurrences(of: "https:", with: "http:"),
            previewFeed.replacingOccurrences(of: "updates-dev.", with: "user@updates-dev."),
            previewFeed + "?token=unused", previewFeed + "#fragment", "",
        ] {
            info["SUFeedURL"] = badFeed
            XCTAssertNil(AppUpdateService.configuredFeed(info))
        }
        info["SUFeedURL"] = previewFeed
        info["SUPublicEDKey"] = "abc="
        XCTAssertNil(AppUpdateService.configuredFeed(info))
        XCTAssertNil(AppUpdateService.configuredFeed([:]))
    }

    func testSparkleRecognizesOptionalDelegateHooks() {
        let driver = AppUpdateDriver(AppUpdates(currentVersion: "1"), feed: "https://updates.example.test")
        for selector in [
            "feedURLStringForUpdater:", "allowedSystemProfileKeysForUpdater:",
            "updater:shouldDownloadReleaseNotesForUpdate:", "updater:willDownloadUpdate:withRequest:",
            "updater:willInstallUpdateOnQuit:immediateInstallationBlock:",
            "updater:willScheduleUpdateCheckAfterDelay:", "updater:didFinishUpdateCycleForUpdateCheck:error:",
        ] {
            XCTAssertTrue(driver.responds(to: NSSelectorFromString(selector)), selector)
        }
    }

    func testManualCheckKeepsTheSystemRequirementThroughBothSparkleCallbacks() {
        let updates = AppUpdates(currentVersion: "1")
        let driver = AppUpdateDriver(updates, feed: "https://updates.example.test")
        let updater = SPUUpdater(hostBundle: .main, applicationBundle: .main, userDriver: driver, delegate: driver)
        updates.onCheck = {}
        let requirement = "OpenHoot 2 requires macOS 26.0 or later."
        let error = NSError(
            domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue),
            userInfo: [
                SPUNoUpdateFoundReasonKey: SPUNoUpdateFoundReason.systemIsTooOld.rawValue,
                NSLocalizedRecoverySuggestionErrorKey: requirement,
            ])
        updates.check()
        var acknowledged = false
        driver.showUpdateNotFoundWithError(error) { acknowledged = true }
        XCTAssertTrue(acknowledged)
        XCTAssertEqual(updates.phase, .failed(AppText(verbatim: requirement)))
        driver.updater(updater, didFinishUpdateCycleFor: .updates, error: error)
        XCTAssertEqual(updates.phase, .failed(AppText(verbatim: requirement)))

        // A manual click can also join a background check with no user driver callback.
        updates.check()
        driver.updater(updater, didFinishUpdateCycleFor: .updatesInBackground, error: error)
        XCTAssertEqual(updates.phase, .failed(AppText(verbatim: requirement)))
        updates.check()
        let current = NSError(
            domain: SUSparkleErrorDomain, code: Int(SUError.noUpdateError.rawValue),
            userInfo: [SPUNoUpdateFoundReasonKey: SPUNoUpdateFoundReason.onLatestVersion.rawValue])
        driver.showUpdateNotFoundWithError(current) {}
        XCTAssertEqual(updates.phase, .latest)
    }

    func testDriverHandlesUnknownLengthAndFullDownloadAfterDelta() {
        let updates = AppUpdates(currentVersion: "1")
        let driver = AppUpdateDriver(updates, feed: "https://updates.example.test")
        driver.showDownloadInitiated {}
        driver.showDownloadDidReceiveData(ofLength: 5)
        XCTAssertEqual(updates.phase, .downloading("", nil))
        driver.showDownloadDidReceiveExpectedContentLength(100)
        driver.showDownloadDidReceiveData(ofLength: 75)
        XCTAssertEqual(updates.phase, .downloading("", 0.75))
        driver.showDownloadInitiated {}
        driver.showDownloadDidReceiveExpectedContentLength(200)
        driver.showDownloadDidReceiveData(ofLength: 20)
        XCTAssertEqual(updates.phase, .downloading("", 0.1))
        driver.showDownloadDidReceiveData(ofLength: .max)
        XCTAssertEqual(updates.phase, .downloading("", 1))
        var installs = 0
        driver.showReady { _ in installs += 1 }
        updates.dismiss()
        XCTAssertEqual(installs, 0)
        updates.restart()
        updates.restart()
        XCTAssertEqual(installs, 1)
    }

    func testConsentWaitsForAManualCheck() {
        let updates = AppUpdates(currentVersion: "1")
        var checks = 0
        updates.onCheck = { checks += 1 }
        updates.offer("2")
        XCTAssertEqual(checks, 0)
        XCTAssertEqual(updates.phase, .offered("2"))
        updates.check()
        XCTAssertEqual(checks, 1)
        XCTAssertEqual(updates.phase, .checking)
    }

    func testOneCheckAtATimeAndDismissOnlyThisVersion() {
        let updates = AppUpdates(currentVersion: "1")
        var checks = 0
        updates.onCheck = { checks += 1 }
        updates.finishChecking()
        XCTAssertEqual(updates.phase, .idle)
        updates.check()
        updates.check()
        updates.download("2")
        updates.check()
        updates.ready("2") {}
        updates.check()
        XCTAssertEqual(checks, 1)
        updates.dismiss()
        XCTAssertFalse(updates.showCard)
        XCTAssertEqual(updates.readyVersion, "2")
        updates.ready("3") { XCTFail("Do not restart after a failed installation") }
        XCTAssertTrue(updates.showCard)
        updates.fail(AppText("安装失败", "Installation failed"))
        updates.restart()
        updates.check()
        XCTAssertEqual(checks, 2)
        updates.disable("Offline")
        updates.check()
        XCTAssertEqual(checks, 2)
    }
}
