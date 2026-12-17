import Foundation
import Testing

@testable import OpenHootClient
@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPageRendering
@testable import OpenHootPresentation
@testable import OpenHootViews

struct AppPreferencesTests {
    @Test func skydiveScreenshotPreferencesKeepExplicitOptOut() throws {
        let suite = "openhoot-skydive-vision-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AppPreferences.skydiveScreenshotsEnabled(in: defaults))
        defaults.set(false, forKey: AppPreferences.skydiveScreenshotsKey)
        let reopened = try #require(UserDefaults(suiteName: suite))
        #expect(!AppPreferences.skydiveScreenshotsEnabled(in: reopened))

    }

    @Test func savedPreferencesSurviveReloadAndUnknownLanguageDoesNotBreakTheUI() throws {
        let suite = "openhoot-settings-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        // Nothing saved: the language follows macOS.
        #expect(AppPreferences.language(in: defaults) == AppPreferences.systemLanguage())
        #expect(AppPreferences.systemLanguage(preferred: ["zh-Hans-CN", "en-US"]) == .chinese)
        #expect(AppPreferences.systemLanguage(preferred: ["en-US", "zh-Hans-CN"]) == .english)
        #expect(AppPreferences.systemLanguage(preferred: []) == .english)
        #expect(AppPreferences.microphoneUID(in: defaults).isEmpty)
        defaults.set(AppLanguage.english.rawValue, forKey: AppPreferences.languageKey)
        defaults.set("fixture-usb", forKey: AppPreferences.microphoneKey)
        let reloaded = try #require(UserDefaults(suiteName: suite))
        #expect(AppPreferences.language(in: reloaded) == .english)
        #expect(AppPreferences.microphoneUID(in: reloaded) == "fixture-usb")
        defaults.set("unsupported", forKey: AppPreferences.languageKey)
        #expect(AppPreferences.language(in: defaults) == AppPreferences.systemLanguage())
    }

    @Test func resultPagesStayOnUntilTurnedOffAndTheChoiceSurvivesReload() throws {
        let suite = "openhoot-settings-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AppPreferences.resultPagesEnabled(in: defaults))
        defaults.set(false, forKey: AppPreferences.resultPagesKey)
        let reloaded = try #require(UserDefaults(suiteName: suite))
        #expect(!AppPreferences.resultPagesEnabled(in: reloaded))
    }

    @Test func draggedResultPageSizeSurvivesReloadAndUnusableValuesKeepDefaults() throws {
        let suite = "openhoot-settings-test-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        #expect(AppPreferences.resultWindowSize(in: defaults) == ResultWindowSize())

        AppPreferences.saveResultWindowSize(ResultWindowSize(width: 1000), in: defaults)
        var reloaded = try #require(UserDefaults(suiteName: suite))
        // A width-only drag leaves the height following the content.
        #expect(AppPreferences.resultWindowSize(in: reloaded) == ResultWindowSize(width: 1000))

        AppPreferences.saveResultWindowSize(
            ResultWindowSize(width: 900, height: 397), in: defaults)
        reloaded = try #require(UserDefaults(suiteName: suite))
        #expect(
            AppPreferences.resultWindowSize(in: reloaded)
                == ResultWindowSize(width: 900, height: 397))

        AppPreferences.saveResultWindowSize(ResultWindowSize(height: 397), in: defaults)
        #expect(defaults.object(forKey: AppPreferences.resultWindowWidthKey) == nil)

        defaults.set("wide", forKey: AppPreferences.resultWindowWidthKey)
        defaults.set(-20.0, forKey: AppPreferences.resultWindowHeightKey)
        #expect(AppPreferences.resultWindowSize(in: defaults) == ResultWindowSize())
        defaults.set(Double.infinity, forKey: AppPreferences.resultWindowWidthKey)
        #expect(AppPreferences.resultWindowSize(in: defaults).width == nil)
    }
}

struct AudioInputSelectionTests {
    private let builtIn = AudioInputDevice(
        uid: "fixture-built-in", objectID: 10, name: "Built-in microphone")
    private let usb = AudioInputDevice(uid: "fixture-usb", objectID: 20, name: "USB microphone")

    @Test func systemSelectionFollowsTheCurrentDefault() throws {
        var snapshot = AudioInputSnapshot(devices: [builtIn, usb], defaultID: builtIn.objectID)
        #expect(try snapshot.selectedDevice(uid: "") == builtIn)
        snapshot.defaultID = usb.objectID
        #expect(try snapshot.selectedDevice(uid: "") == usb)
    }

    @Test func explicitSelectionSurvivesDefaultAndObjectIDChanges() throws {
        var snapshot = AudioInputSnapshot(devices: [builtIn, usb], defaultID: builtIn.objectID)
        #expect(try snapshot.selectedDevice(uid: usb.uid) == usb)
        let reconnected = AudioInputDevice(uid: usb.uid, objectID: 99, name: usb.name)
        snapshot.devices = [builtIn, reconnected]
        #expect(try snapshot.selectedDevice(uid: usb.uid) == reconnected)
    }

    @Test func disconnectedExplicitSelectionNeverUsesAnotherMicrophone() {
        let snapshot = AudioInputSnapshot(devices: [builtIn], defaultID: builtIn.objectID)
        #expect(throws: AudioInputError.self) { try snapshot.selectedDevice(uid: usb.uid) }
    }

    @Test func noDefaultInputIsAnExplicitFailure() {
        let noInput = AudioInputSnapshot(devices: [], defaultID: nil)
        let missingDefault = AudioInputSnapshot(devices: [usb], defaultID: builtIn.objectID)
        #expect(throws: AudioInputError.self) { try noInput.selectedDevice(uid: "") }
        #expect(throws: AudioInputError.self) { try missingDefault.selectedDevice(uid: "") }
        #expect(throws: Never.self) { try missingDefault.selectedDevice(uid: usb.uid) }
    }
}
