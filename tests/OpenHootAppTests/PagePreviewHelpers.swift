import AppKit
import SwiftUI

@testable import OpenHootInterface
@testable import OpenHootViews

/// Runs with the interface in one language. L10n reads the process defaults, so only the copy in
/// memory changes.
@MainActor func withInterface(in language: AppLanguage, _ body: @MainActor () async throws -> Void) async rethrows {
    let defaults = UserDefaults.standard
    let domain = UserDefaults.argumentDomain
    let arguments = defaults.volatileDomain(forName: domain)
    var localized = arguments
    localized[AppPreferences.languageKey] = language.rawValue
    defaults.setVolatileDomain(localized, forName: domain)
    defer { defaults.setVolatileDomain(arguments, forName: domain) }
    try await body()
}

/// AppKit leaves what scrolls out of the accessibility tree until an assistive app sets this attribute,
/// as VoiceOver does. It holds for the whole test process, so a test that needs it turns it off again;
/// a view that was read while it was on goes on answering.
@MainActor func announceAssistiveApp(_ running: Bool) {
    _ = NSApplication.shared.perform(
        Selector(("accessibilitySetValue:forAttribute:")), with: running as NSNumber, with: "AXEnhancedUserInterface")
}

/// A page of the main window as it stands under the top bar, in a window that is never shown.
@MainActor final class PagePreview {
    let host: NSView
    let window: NSWindow

    init(_ page: some View, width: CGFloat = 1_040, height: CGFloat = 720) {
        _ = NSApplication.shared
        let size = NSSize(width: width, height: height - MainTopBar.height)
        let host = NSHostingView(
            rootView: page.frame(width: size.width, height: size.height, alignment: .top)
                .font(.system(size: 14)).foregroundStyle(MainTheme.text).background(MainTheme.panel)
                .tint(MainTheme.accent).environment(\.colorScheme, .light)
                .environment(\.locale, AppPreferences.language().locale)
                .environment(\.forceReduceMotion, true).environment(\.accessibilityEnabled, true))
        host.sizingOptions = []
        window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        self.host = host
        host.layoutSubtreeIfNeeded()
    }

    func close() { window.contentView = nil }

    /// Every label and value VoiceOver would read, in order.
    var spoken: [String] { Self.spoken(in: host) }

    private static func spoken(in node: AnyObject) -> [String] {
        let label: String? = node.accessibilityLabel?()
        let value: Any? = node.accessibilityValue?()
        let own = [label, value as? String].compactMap { $0 }.filter { !$0.isEmpty }
        return own + (node.accessibilityChildren?() ?? []).flatMap { spoken(in: $0 as AnyObject) }
    }
}
