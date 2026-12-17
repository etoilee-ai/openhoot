import ApplicationServices
import Foundation
import OpenHootContracts
import Testing

@testable import OpenHootDesktop

/// Synthetic metadata only. No AX queries, real signatures, global monitors or mouse events.
struct SkydiveSurfaceIdentityTests {
    private let app = SkydiveSurfaceIdentity(bundle: "example.a", publisher: "team", browser: false)
    private let browser = SkydiveSurfaceIdentity(bundle: "example.b", publisher: "team", browser: true)
    private let other = SkydiveSurfaceIdentity(bundle: "example.c", publisher: "team", browser: true)

    private func context(
        _ url: String? = nil, privacy: Bool? = false, profile: String? = nil, attested: Bool = true,
        chrome: Bool = true
    ) throws -> SkydiveLocation {
        let site = try url.map { try #require(SkydiveLocation.Site($0)) }
        return SkydiveLocation(
            site: site, windowRole: "AXStandardWindow", privateMode: privacy, partition: profile,
            attested: attested, chrome: chrome, navigation: site?.navigation ?? 0)
    }

    private func surface(
        _ location: SkydiveLocation, _ app: SkydiveSurfaceIdentity, version: String = "2", window: UUID = UUID()
    ) throws -> SkydiveSurfaceInfo {
        let info = try #require(
            location.info(app: app, name: "Desktop", version: version, window: window, controls: [], demonstration: nil)
        )
        #expect(info.valid)
        return info
    }

    @Test func bindsNativeIdentityToPublisherAndKeepsBrowserChromeSeparate() throws {
        let host = try context()
        let one = try surface(host, app)
        let two = try surface(host, app, version: "3")
        let collision = SkydiveSurfaceIdentity(bundle: "example.a", publisher: "other", browser: false)
        let chrome = try surface(host, browser)
        let page = try surface(context("https://docs.invalid/"), browser)
        #expect(one.scope == two.scope && one.revision != two.revision)
        #expect(one.scope != collision.app && one.kind == .desktop)
        #expect(chrome.kind == .browser && page.kind == .web && chrome.scope != page.scope)
        let partial = try context(chrome: false)
        #expect(
            partial.info(app: browser, name: "Demo", version: "1", window: UUID(), controls: [], demonstration: nil)
                == nil)
    }

    @Test func siteIdentitySeparatesOriginsAndProfilesWithoutLeakingResourceIdentifiers() throws {
        let raw = "https://docs.invalid/files/89342?session=private#notes"
        let a = try context(raw)
        let b = try context("https://DOCS.invalid:443/files/28912")
        let page = try surface(a, browser)
        let equivalent = try surface(b, other)
        #expect(a != b)
        #expect(page == equivalent && page.page.hasPrefix("public.") && !page.transient)
        let settings = try surface(context("https://docs.invalid/settings"), browser)
        #expect(settings.scope == page.scope && settings.page != page.page)
        let encoded = String(decoding: try JSONEncoder().encode(page), as: UTF8.self)
        for forbidden in ["https:", "files", "session", "notes", "private", "89342"] {
            #expect(!encoded.contains(forbidden))
        }
        for url in ["http://docs.invalid/", "https://docs.invalid:8443/", "https://shop.invalid/"] {
            let otherSite = try surface(context(url), browser)
            #expect(otherSite.scope != page.scope)
        }
        let workspace = try surface(context(raw, profile: "isolated"), browser)
        #expect(workspace.scope != page.scope && !workspace.page.hasPrefix("public."))
        let publicOnly = try surface(context(raw, privacy: nil, profile: "isolated"), browser)
        #expect(publicOnly == page)
        let route = try surface(context("https://docs.invalid/#/settings"), browser)
        let changed = try surface(context("https://docs.invalid/#/activity"), browser)
        #expect(route.scope == changed.scope && route.page != changed.page)
    }

    @Test func rejectsUntrustedDocumentsAndSuppressesPrivateWindows() throws {
        for url in [
            "about:blank", "file:///tmp/file", "https://user:secret@site.invalid", "https://site.invalid:0",
            "javascript:1", "http://invalid..host/",
        ] {
            #expect(SkydiveLocation.Site(url) == nil)
        }
        for name in ["Incognito", "Sample — Private Browsing", "Case (InPrivate)", "无痕浏览"] {
            #expect(SkydiveLocation.privateWindow(name))
        }
        let privatePage = try context("https://docs.invalid/", privacy: true)
        #expect(
            privatePage.info(app: browser, name: "Demo", version: "1", window: UUID(), controls: [], demonstration: nil)
                == nil)
        let uncertain = try context("https://docs.invalid/", privacy: nil, attested: false)
        let id = UUID()
        let one = try surface(uncertain, browser, window: id)
        let two = try surface(uncertain, browser, window: id)
        let third = try surface(uncertain, browser)
        #expect(one.transient && one == two && one.scope != third.scope)
        let local = try surface(context("http://127.0.0.1:8100/"), browser)
        #expect(local.transient && local.name == "Web")
    }

    @Test func menuFallbackRejectsPrivateWindowsDocumentsAndTimeouts() throws {
        typealias Reader = SkydiveFocusContext.Reader
        var missing = AXError.attributeUnsupported
        var timeout = AXError.cannotComplete
        let absent = try #require(AXValueCreate(.axError, &missing))
        let failure = try #require(AXValueCreate(.axError, &timeout))
        let window: [AnyObject] = [
            "Editor" as NSString, absent, "AXStandardWindow" as NSString, absent, absent, absent, absent,
        ]
        #expect(Reader.allowsNativeMenu(window))
        for (index, value) in [
            (0, "Private" as NSString), (3, true as NSNumber), (4, failure),
            (1, "https://example.invalid" as NSString), (6, failure),
        ] as [(Int, AnyObject)] {
            var changed = window
            changed[index] = value
            #expect(!Reader.allowsNativeMenu(changed))
        }
    }

    @Test func restrictsLearnedCommandsToActionsAndExplicitMenuShortcuts() {
        typealias Scan = SkydiveSurfaceInventory
        #expect(Scan.shortcut("p", flags: 1) == "⇧⌘P")
        #expect(Scan.shortcut("d", flags: 14) == "⌃⌥D")
        #expect(Scan.shortcut("p", flags: nil) == nil)
        #expect(Scan.shortcut("P", flags: 8) == nil)
        #expect(Scan.shortcut("abc", flags: 0) == nil)
        #expect(Scan.command(role: "search_field", label: "Find", region: "toolbar")?.role == "searchfield")
        #expect(Scan.command(role: "menu_item", label: "Sample Document", region: "menu") == nil)
        #expect(Scan.command(role: "menu_item", label: "Print", region: "menu", shortcut: "⌘P")?.shortcut == "⌘P")
        #expect(SkydiveFocusContext.Role("AXTextField").attributes == ["AXPlaceholderValue"])
        #expect(Scan.command(role: "text_field", label: "Filter", region: "toolbar")?.role == "textfield")
        #expect(Scan.command(role: "tab", label: "Tools", region: "tabgroup")?.role == "tab")
        for role in ["row", "cell", "tab", "text", "link", "password_field"] {
            #expect(Scan.command(role: role, label: "Message", region: "window") == nil)
        }
        for label in [
            "Open “Personal”", "person@site.invalid", "Account", "4 messages", "token", "https://site.invalid/",
        ] {
            #expect(Scan.command(role: "button", label: label, region: "toolbar") == nil)
        }
    }

    @Test func onlyRecentUniqueHitsAreCandidatesForLearning() throws {
        typealias Scan = SkydiveSurfaceInventory
        let item = try #require(Scan.command(role: "button", label: "Options", region: "toolbar"))
        let point = CGPoint(x: 3, y: 5)
        let hit = Scan.Hit(command: item, bounds: CGRect(x: 0, y: 0, width: 10, height: 10))
        let now = ContinuousClock.Instant.now
        let current = Scan(commands: [item], hits: [hit], sampled: now)
        #expect(current.demonstration(at: point, now: now) == item)
        #expect(current.demonstration(at: point, now: now + .seconds(2)) == nil)
        #expect(current.demonstration(at: CGPoint(x: 20, y: 20), now: now) == nil)
        let duplicate = Scan(commands: [item], hits: [hit, hit], sampled: now)
        #expect(duplicate.demonstration(at: point, now: now) == nil)
    }

    @Test func navigationInvalidatesFocusEvenWhenWindowTitleAndFocusedRoleStayTheSame() throws {
        var before = SkydiveFocusContext.Info(pid: 21, app: "Sample", bundle: "example.a", title: "Home")
        before.location = try context("https://docs.invalid/")
        var after = before
        after.location = try context("https://shop.invalid/")
        #expect(!before.sameFocus(as: after))
        #expect(before.validated(front: 21, trusted: true, secureInput: true)?.location == nil)
    }
}
