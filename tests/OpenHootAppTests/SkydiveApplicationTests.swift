import AppKit
import UniformTypeIdentifiers
import XCTest

@testable import OpenHootDesktop

final class SkydiveApplicationTests: XCTestCase {
    func testLocalizedNamesAndBundleIdentifiersMatchTheSameApplication() throws {
        let item = SkydiveApplications.Candidate(
            url: URL(fileURLWithPath: "/Applications/WeChat.app"), identifier: "com.tencent.xinWeChat",
            title: "WeChat", aliases: ["微信"])
        for name in ["微信", "We Chat", "ＷｅＣｈａｔ", "WeChat.app", "com.tencent.xinWeChat", "微信。"] {
            let key = try XCTUnwrap(SkydiveApplications.key(name))
            XCTAssertEqual(SkydiveApplications.match(key, in: [item]), item)
        }
        for input in ["/Applications/Notes.app", "https://example.invalid", "../Foo", "file:document", ""] {
            XCTAssertNil(SkydiveApplications.key(input))
        }
    }

    func testSystemAssociationsAreBareTypesOrSchemesOnly() throws {
        typealias Association = SkydiveApplications.Association
        XCTAssertEqual(Association("application/pdf"), .content(.pdf))
        XCTAssertEqual(Association("webcal:"), .scheme(try XCTUnwrap(URL(string: "webcal:"))))
        for input in ["file:document", "mailto:me@example.invalid", "webcal://host/path", "text/*", "/A.app", "Finder"]
        {
            XCTAssertNil(Association(input))
        }
    }

    func testPartialAndAmbiguousNamesCannotReplaceALaunchTarget() {
        let first = SkydiveApplications.Candidate(
            url: URL(fileURLWithPath: "/A/Test.app"), identifier: "a", title: "Test")
        let second = SkydiveApplications.Candidate(
            url: URL(fileURLWithPath: "/B/Test.app"), identifier: "b", title: "Test")
        XCTAssertNil(SkydiveApplications.match("test", in: [first, second]))
        XCTAssertNil(SkydiveApplications.match("tes", in: [first]))
    }

    func testNativeActivationVerifiesBothTheBundleAndPath() {
        let path = URL(fileURLWithPath: "/Applications/Fixture.app")
        let candidate = SkydiveApplications.Candidate(url: path, identifier: "sample.test", title: "Fixture")
        let launch = SkydiveApplications.Launch(requested: "示例", resolved: candidate)
        XCTAssertEqual(launch.argument, candidate.identifier)
        XCTAssertTrue(launch.matches(identifier: candidate.identifier, url: path, title: "示例"))
        XCTAssertFalse(launch.matches(identifier: "sample.other", url: path, title: "Fixture"))
        XCTAssertFalse(
            launch.matches(
                identifier: candidate.identifier, url: path.appendingPathComponent("Other"), title: "Fixture"))
        let native = SkydiveApplications.Launch(requested: candidate.identifier, resolved: nil)
        XCTAssertEqual(native.argument, candidate.identifier)
        XCTAssertTrue(native.matches(identifier: candidate.identifier, url: path, title: "Fixture"))
        XCTAssertFalse(native.matches(identifier: "sample.test.other", url: path, title: "Fixture"))
    }

    func testSimpleActivationResolvesAnInstallationEvenWhenSeveralInstancesAreRunning() {
        let url = URL(fileURLWithPath: "/Applications/Fixture.app")
        let app = SkydiveApplications.Candidate(url: url, identifier: "sample.editor", title: "Fixture")
        let fields: [String: Any] = ["app": app.identifier, "activate": true]
        for name in ["Fixture", app.identifier, "browser"] {
            let launch = SkydiveApplications.Launch(requested: name, resolved: app)
            XCTAssertEqual(launch.route(fields: fields) { _ in [] }, .application(url))
            XCTAssertEqual(
                launch.route(fields: fields) { identifier in
                    XCTAssertEqual(identifier, app.identifier)
                    return [url, url]
                }, .application(url))
            let other = URL(fileURLWithPath: "/Applications/Other/Fixture.app")
            XCTAssertEqual(launch.route(fields: fields) { _ in [url, other] }, .ambiguous)
            XCTAssertEqual(launch.route(fields: fields) { _ in [nil] }, .ambiguous)
        }
    }

    func testUnresolvedAndSpecialLaunchRequestsKeepTheirOriginalTransport() {
        let url = URL(fileURLWithPath: "/Applications/Fixture.app")
        let app = SkydiveApplications.Candidate(url: url, identifier: "sample.editor", title: "Fixture")
        let plain: [String: Any] = ["app": app.identifier, "activate": true]
        let ambiguous = SkydiveApplications.Launch(requested: "Fixture", resolved: nil)
        XCTAssertEqual(ambiguous.route(fields: plain) { _ in [] }, .standard)
        let launch = SkydiveApplications.Launch(requested: "Fixture", resolved: app)
        let overrides: [[String: Any]] = [
            ["activate": false], ["app": "another.editor"], ["args": ["document"]], ["no_attach": true],
            ["cdp": true], ["timeout": 5000],
        ]
        for override in overrides {
            let fields = plain.merging(override) { _, new in new }
            XCTAssertEqual(launch.route(fields: fields) { _ in [] }, .standard)
        }
    }

    /// Read the system's two registrations only. Never launch an application or visit a URL.
    @MainActor
    func testLocalLaunchServicesResolution() async throws {
        guard ProcessInfo.processInfo.environment["OPENHOOT_SKYDIVE_RESOLVE_APPS"] == "1" else {
            throw XCTSkip("Requires a configured default browser and WeChat.")
        }
        let workspace = NSWorkspace.shared
        let scheme = try XCTUnwrap(URL(string: "https://example.invalid/"))
        let browser = try XCTUnwrap(workspace.urlForApplication(toOpen: scheme))
        let wechat = try XCTUnwrap(workspace.urlForApplication(withBundleIdentifier: "com.tencent.xinWeChat"))
        for (query, expected) in [
            ("https:", browser), ("浏览器", browser), ("default browser", browser), ("browser", browser),
            ("系统默认浏览器", browser), ("system default browser", browser), ("微信", wechat), ("WeChat", wechat),
        ] {
            guard let app = await SkydiveApplications.resolve(query) else {
                XCTFail("No unique resolution for \(query)")
                continue
            }
            XCTAssertEqual(app.url.path, expected.resolvingSymlinksInPath().standardizedFileURL.path)
            print("Resolved \(query) → \(app.identifier)")
        }
    }

    func testNamedBrowsersDoNotRequestTheSystemHandler() {
        XCTAssertTrue(SkydiveApplications.requestsDefaultBrowser("system default browser"))
        XCTAssertFalse(SkydiveApplications.requestsDefaultBrowser("Google Chrome"))
        XCTAssertFalse(SkydiveApplications.requestsDefaultBrowser("Safari"))
    }
}
