import ApplicationServices
import Foundation
import OpenHootContracts
import Security

/// Process identity is established once per activation, off the main actor.
/// Signing teams survive an upgrade. A bundle identifier alone proves nothing.
struct SkydiveSurfaceIdentity: Sendable {
    let app: String
    let browser: Bool

    init(bundle: String, publisher: String, browser: Bool) {
        app = SkydiveSurfaceInfo.digest("app/" + publisher + "/" + bundle)
        self.browser = browser
    }

    @concurrent static func inspect(pid: pid_t, bundle: String) async -> Self? {
        var guest: SecCode?
        var code: SecStaticCode?
        var appleRoot: SecRequirement?
        let attributes = [kSecGuestAttributePid as String: pid] as CFDictionary
        guard !Task.isCancelled, !bundle.isEmpty,
            SecCodeCopyGuestWithAttributes(nil, attributes, [], &guest) == errSecSuccess, let guest,
            SecRequirementCreateWithString("anchor apple generic" as CFString, [], &appleRoot) == errSecSuccess,
            let appleRoot, SecCodeCheckValidity(guest, [], appleRoot) == errSecSuccess,
            SecCodeCopyStaticCode(guest, [], &code) == errSecSuccess, let code
        else { return nil }
        return metadata(code, bundle: bundle, guest: guest)
    }

    /// Display-only lookup, even after the app quits. Never authorizes a live session.
    static func searchScope(for app: SkydiveApplications.Candidate) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(app.url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        return metadata(code, bundle: app.identifier)?.app
    }

    private static func metadata(_ code: SecStaticCode, bundle: String, guest: SecCode? = nil) -> Self? {
        var signing: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &signing) == errSecSuccess,
            let values = signing as? [String: Any], values[kSecCodeInfoIdentifier as String] as? String == bundle
        else { return nil }
        let publisher: String
        if let team = values[kSecCodeInfoTeamIdentifier as String] as? String, !team.isEmpty {
            publisher = "team/" + team
        } else {
            var apple: SecRequirement?
            guard SecRequirementCreateWithString("anchor apple" as CFString, [], &apple) == errSecSuccess,
                let apple
            else { return nil }
            let valid =
                guest.map { SecCodeCheckValidity($0, [], apple) }
                ?? SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSBasicValidateOnly), apple)
            guard valid == errSecSuccess else { return nil }
            publisher = "platform"
        }
        let plist = values[kSecCodeInfoPList as String] as? [String: Any]
        let handlers = plist?["CFBundleURLTypes"] as? [[String: Any]] ?? []
        let browser = handlers.contains { handler in
            let schemes = handler["CFBundleURLSchemes"] as? [String] ?? []
            return schemes.contains { ["http", "https"].contains($0.lowercased()) }
        }
        return Self(bundle: bundle, publisher: publisher, browser: browser)
    }
}

/// Neither a raw location nor an individual resource identifier leaves the AX
/// reader. The process-local stamp still invalidates drafts on navigation.
struct SkydiveLocation: Equatable, Sendable {
    struct Site: Equatable, Sendable {
        let host: String
        let origin: String
        let page: String
        let navigation: Int

        init?(_ raw: String) {
            guard raw.utf8.count <= 8192, !raw.contains("\\"),
                let parts = URLComponents(string: raw, encodingInvalidCharacters: false),
                let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
                parts.user == nil, parts.password == nil,
                let domain = parts.host?.lowercased(), domain.utf8.count <= 253,
                domain.wholeMatch(of: #/[a-z0-9.-]+/#) != nil,
                !domain.hasPrefix("."), !domain.contains(".."),
                (1...65535).contains(parts.port ?? 1)
            else { return nil }
            let port = parts.port ?? (scheme == "https" ? 443 : 80)
            origin = "\(scheme)://\(domain):\(port)"
            navigation = raw.hashValue
            // Never surface local host names, IP addresses or opaque subdomains.
            let labels = domain.split(separator: ".")
            let visible =
                labels.count >= 2 && labels.allSatisfy { $0.count <= 24 }
                && labels.last?.allSatisfy(\.isLetter) == true
                && ![".local", ".internal", ".localhost", ".lan", ".home.arpa"].contains(where: domain.hasSuffix)
            host = visible && domain.count <= 72 ? domain : "Web"
            var route = parts.percentEncodedPath
            if let fragment = parts.percentEncodedFragment, fragment.hasPrefix("/") {
                route += "/#/" + fragment.prefix { $0 != "?" }
            }
            let segments = route.split(separator: "/").prefix(12).map { part in
                part.count <= 28 && part.wholeMatch(of: #/[a-zA-Z][a-zA-Z_-]*/#) != nil ? String(part) : "*"
            }
            page = SkydiveSurfaceInfo.digest("route/" + segments.joined(separator: "/"))
        }
    }

    let site: Site?
    let windowRole: String
    let privateMode: Bool?
    let partition: String?
    let attested: Bool
    let chrome: Bool
    let navigation: Int

    static func privateWindow(_ title: String?) -> Bool {
        guard let title else { return false }
        return title.contains(
            #/(?i:\b(?:incognito|inprivate|private)\b|隐私浏览|无痕|隐身模式|私人浏览|私密浏览|隱私權瀏覽|無痕|プライベート|시크릿 모드|개인정보 보호 브라우징)/#
        )
    }

    func info(
        app: SkydiveSurfaceIdentity, name: String, version: String, window: UUID,
        controls: [SkydiveAffordance], demonstration: SkydiveAffordance?, edited: SkydiveAffordance? = nil
    ) -> SkydiveSurfaceInfo? {
        guard privateMode != true else { return nil }
        if let site {
            // Sharing across signed browsers requires a secure origin independently
            // confirmed by the focused WebArea and the native document. Without a
            // verified profile, only static UI capabilities can enter that scope.
            let ephemeral = !attested || !app.browser || site.host == "Web" || !site.origin.hasPrefix("https://")
            let shared = !ephemeral && (privateMode == nil || partition == nil)
            let key: String
            if ephemeral {
                key = "window/" + window.uuidString
            } else if let partition, !shared {
                key = "profile/" + app.app + "/" + partition
            } else {
                key = "public"
            }
            let scope = SkydiveSurfaceInfo.digest("web/" + site.origin + "/" + key)
            return .init(
                scope: scope, name: site.host, page: shared ? "public." + site.page : site.page, revision: "",
                kind: .web,
                controls: controls, demonstration: shared ? nil : demonstration, transient: ephemeral,
                windowID: shared ? nil : window, edited: shared || ephemeral ? nil : edited)
        }
        // Partial web hierarchies can end at a native window before a WebArea
        // appears. Only learn host shortcuts in a proven native browser region.
        guard !app.browser || chrome else { return nil }
        return .init(
            scope: app.app, name: String(name.prefix(72)),
            page: SkydiveSurfaceInfo.digest("window/" + windowRole), revision: String(version.prefix(96)),
            kind: app.browser ? .browser : .desktop,
            controls: controls, demonstration: demonstration, windowID: window, edited: edited)
    }
}

extension SkydiveFocusContext.Reader {
    // These optional privacy/profile hints belong to the native window only.
    // Most apps do not expose them. Absence must not imply normal browsing.
    static let locationFields = [
        kAXSubroleAttribute, "AXPrivateBrowsing", "AXIsPrivate", "AXProfileIdentifier", kAXURLAttribute,
    ]

    /// No page identity can be inferred without a focused element. Keep only
    /// the native menu, and reject private windows, URLs and failed AX reads.
    static func allowsNativeMenu(_ metadata: [AnyObject]) -> Bool {
        guard metadata.count == 2 + locationFields.count, !SkydiveLocation.privateWindow(metadata[0] as? String),
            metadata[3] as? Bool != true, metadata[4] as? Bool != true
        else { return false }
        for index in [0, 1, 3, 4, 6] {
            let value = metadata[index]
            if CFGetTypeID(value) == AXValueGetTypeID() {
                var error = AXError.failure
                guard AXValueGetValue(value as! AXValue, .axError, &error),
                    error == .noValue || error == .attributeUnsupported
                else { return false }
            } else if index == 1 || index == 6 {
                return false
            }
        }
        return true
    }

    /// Walk out from the actual focused field. An AX title, link target, or an
    /// editable address field is never proof of the document origin.
    func location(window: AXUIElement, focused: AXUIElement, metadata: [AnyObject]?)
        -> (address: SkydiveLocation, root: AXUIElement)?
    {
        guard let metadata, metadata.count == 2 + Self.locationFields.count,
            !SkydiveLocation.privateWindow(metadata[0] as? String)
        else { return nil }
        let modes = [metadata[3], metadata[4]].compactMap { $0 as? Bool }
        guard !modes.contains(true) else { return nil }
        let partition = (metadata[5] as? String).flatMap {
            (1...128).contains($0.utf8.count) ? SkydiveSurfaceInfo.digest($0) : nil
        }
        let document = (metadata[1] as? String) ?? (metadata[1] as? URL)?.absoluteString
        let windowURL = (metadata[6] as? URL)?.absoluteString ?? (metadata[6] as? String)
        let expected = (document ?? windowURL).flatMap(SkydiveLocation.Site.init)
        if let native = windowURL.flatMap(SkydiveLocation.Site.init), let expected,
            native.origin != expected.origin
        {
            return nil
        }
        var node = focused
        var area: AXUIElement?
        var site: SkydiveLocation.Site?
        var inToolbar = false
        for _ in 0..<24 {
            if CFEqual(node, window) {
                guard site != nil || inToolbar || expected == nil else { return nil }
                let address = SkydiveLocation(
                    site: site, windowRole: metadata[2] as? String ?? "window",
                    privateMode: modes.first, partition: partition, attested: expected != nil && site != nil,
                    chrome: inToolbar, navigation: site?.navigation ?? document?.hashValue ?? windowURL?.hashValue ?? 0)
                return (address, area ?? window)
            }
            guard let row = attributes(node, [kAXRoleAttribute, kAXParentAttribute]),
                let role = row[0] as? String, let parent = element(row[1])
            else { return nil }
            if role == "AXWebArea" {
                // Do not treat a child frame as the active top-level page.
                guard area == nil, let value = attributes(node, [kAXURLAttribute])?.first else { return nil }
                let raw = (value as? URL)?.absoluteString ?? value as? String
                guard let page = raw.flatMap(SkydiveLocation.Site.init),
                    expected == nil || page.origin == expected?.origin
                else { return nil }
                area = node
                site = page
            }
            if role == kAXToolbarRole { inToolbar = true }
            node = parent
        }
        return nil
    }
}
