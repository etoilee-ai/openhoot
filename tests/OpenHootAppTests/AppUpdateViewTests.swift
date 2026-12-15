import AppKit
import SwiftUI
import XCTest

@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootViews

/// Keep the production controls out of scroll views, whose offscreen contents
/// AppKit omits from the accessibility tree.
private struct UpdateControls: View {
    let updates: AppUpdates

    var body: some View {
        HStack(spacing: 0) {
            if updates.showCard {
                AppUpdateCard(updates: updates)
                    .padding(.horizontal, 12).frame(width: 216)
            }
            SettingsSection(L10n.text("通用", "General")) {
                AppUpdateRow(updates: updates)
            }
            .padding(.horizontal, 32).frame(maxHeight: .infinity)
            .background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 16))
            .padding(10)
        }
        .font(.system(size: 14)).foregroundStyle(MainTheme.text)
        .background(MainTheme.side).tint(MainTheme.accent)
        .environment(\.colorScheme, .dark).environment(\.forceReduceMotion, true)
        .environment(\.accessibilityEnabled, true)
    }
}

@MainActor
final class AppUpdateViewTests: XCTestCase {
    func testCheckRetryDownloadAndRestartAfterLater() async throws {
        let updates = AppUpdates(currentVersion: "OpenHoot 1.0 (445)")
        let version = "1.0 (446)"
        var checks = 0
        var restarts = 0
        updates.onCheck = { checks += 1 }

        // L10n reads the process defaults. Override the language only in memory.
        let defaults = UserDefaults.standard
        let domain = UserDefaults.argumentDomain
        let arguments = defaults.volatileDomain(forName: domain)
        var localized = arguments
        localized[AppPreferences.languageKey] = AppLanguage.chinese.rawValue
        defaults.setVolatileDomain(localized, forName: domain)
        defer { defaults.setVolatileDomain(arguments, forName: domain) }

        let host = NSHostingView(rootView: UpdateControls(updates: updates))
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 920, height: 210),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.contentView = host
        defer { window.contentView = nil }

        func press(_ id: String) async throws {
            try await waitForLayout(in: host) {
                accessibilityNode(id, in: host)?.isAccessibilityEnabled?() == true
            }
            let button = try XCTUnwrap(accessibilityNode(id, in: host))
            XCTAssertEqual(button.accessibilityPerformPress?(), true)
        }
        func hasStatus(_ status: String, in node: AnyObject) -> Bool {
            let label: String? = node.accessibilityLabel?()
            let value: Any? = node.accessibilityValue?()
            if label?.contains(status) == true || (value as? String)?.contains(status) == true { return true }
            return (node.accessibilityChildren?() ?? []).contains { hasStatus(status, in: $0 as AnyObject) }
        }
        func verify(_ name: String, status: String) async throws {
            try await waitForLayout(in: host) { hasStatus(status, in: host) }
            if ProcessInfo.processInfo.environment["OPENHOOT_VIEW_PREVIEW_DIR"] != nil {
                try renderPreview("update-\(name)", in: host)
            }
        }

        try await press("update-check")
        XCTAssertEqual(updates.phase, .checking)
        XCTAssertEqual(checks, 1)
        try await verify("checking", status: "正在检查更新")

        updates.finishChecking()
        XCTAssertEqual(updates.phase, .latest)
        try await verify("latest", status: "已是最新版本")

        try await press("update-check")
        let error = AppText("无法连接更新服务器", "Could not connect to the update server")
        updates.fail(error)
        XCTAssertEqual(updates.phase, .failed(error))
        try await verify("failure", status: "无法连接更新服务器")

        try await press("update-check")
        XCTAssertEqual(checks, 3)
        updates.download(version, progress: 0.62)
        XCTAssertEqual(updates.phase, .downloading(version, 0.62))
        XCTAssertFalse(updates.showCard)
        try await verify("download", status: "正在后台下载 \(version)")

        updates.ready(version) { restarts += 1 }
        try await waitForLayout(in: host) {
            accessibilityNode("update-restart-card", in: host) != nil
                && accessibilityNode("update-restart", in: host) != nil
        }
        try await verify("ready", status: "\(version) 已下载好")
        try await press("update-later")
        try await waitForLayout(in: host) { accessibilityNode("update-restart-card", in: host) == nil }
        XCTAssertFalse(updates.showCard)
        XCTAssertEqual(updates.readyVersion, version)
        XCTAssertEqual(restarts, 0)
        try await verify("later", status: "\(version) 已下载好")

        try await press("update-restart")
        XCTAssertEqual(updates.phase, .restarting)
        XCTAssertEqual(restarts, 1)
    }

    func testRestartFromSidebar() async throws {
        let updates = AppUpdates(currentVersion: "OpenHoot 1.0 (445)")
        var restarts = 0
        updates.ready("1.0 (446)") { restarts += 1 }
        let host = NSHostingView(
            rootView: AppUpdateCard(updates: updates).frame(width: 192).environment(\.accessibilityEnabled, true))
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: host.fittingSize),
            styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        try await waitForLayout(in: host) { accessibilityNode("update-restart-card", in: host) != nil }
        let button = try XCTUnwrap(accessibilityNode("update-restart-card", in: host))
        XCTAssertEqual(button.accessibilityPerformPress?(), true)
        XCTAssertEqual(updates.phase, .restarting)
        XCTAssertEqual(restarts, 1)
    }
}
