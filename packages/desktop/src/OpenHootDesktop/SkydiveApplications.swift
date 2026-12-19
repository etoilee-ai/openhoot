import AppKit
import OpenHootContracts
import UniformTypeIdentifiers

/// Discover application bundles locally. Only an exact, unique alias can replace a launch target.
struct SkydiveApplications {
    struct Candidate: Sendable, Equatable {
        let url: URL
        let identifier: String
        let aliases: Set<String>

        init(url: URL, identifier: String, title: String, aliases: [String] = []) {
            self.url = url
            self.identifier = identifier
            self.aliases = Set(([title, identifier] + aliases).compactMap(SkydiveApplications.key))
        }

        init?(_ location: URL) {
            let url = location.resolvingSymlinksInPath().standardizedFileURL
            guard url.isFileURL, url.pathExtension.lowercased() == "app", let bundle = Bundle(url: url),
                let id = bundle.bundleIdentifier, bundle.executableURL != nil,
                bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
                (bundle.object(forInfoDictionaryKey: "LSBackgroundOnly") as? Bool) != true
            else { return nil }
            let name = url.deletingPathExtension().lastPathComponent
            let display = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? name
            var aliases = [name, display, bundle.object(forInfoDictionaryKey: "CFBundleName") as? String ?? name]
            for language in ["zh-Hans", "zh-Hant", "en"] {
                guard
                    let file = bundle.url(
                        forResource: "InfoPlist", withExtension: "strings",
                        subdirectory: nil, localization: language),
                    let values = NSDictionary(contentsOf: file) as? [String: Any]
                else { continue }
                for field in ["CFBundleDisplayName", "CFBundleName"] {
                    if let alias = values[field] as? String { aliases.append(alias) }
                }
            }
            self.init(url: url, identifier: id, title: display, aliases: aliases)
        }
    }

    /// Resolve an association locally, without opening a document or sending a URL to its handler.
    enum Association: Equatable {
        case scheme(URL)
        case content(UTType)

        init?(_ name: String) {
            guard name.utf8.count <= 140 else { return nil }
            if name.wholeMatch(of: #/[A-Za-z][A-Za-z0-9+.\-]*:/#) != nil, let url = URL(string: name) {
                self = .scheme(url)
            } else if name.wholeMatch(of: #/[a-zA-Z][\w.+\-]*\/[a-zA-Z0-9][\w.+\-]*/#) != nil,
                let type = UTType(mimeType: name), !type.isDynamic
            {
                self = .content(type)
            } else {
                return nil
            }
        }

        @MainActor func handler() -> URL? {
            switch self {
            case .scheme(let url): NSWorkspace.shared.urlForApplication(toOpen: url)
            case .content(let type): NSWorkspace.shared.urlForApplication(toOpen: type)
            }
        }
    }

    /// Translate a known alias only when Launch Services agrees on its bundle and location.
    /// Other native launch arguments pass through unchanged.
    struct Launch {
        let requested: String
        let resolved: Candidate?

        @MainActor static func prepare(_ requested: String) async -> Self {
            guard let app = await resolve(requested),
                NSWorkspace.shared.urlForApplication(withBundleIdentifier: app.identifier)?
                    .resolvingSymlinksInPath().standardizedFileURL == app.url
            else { return Self(requested: requested, resolved: nil) }
            return Self(requested: requested, resolved: app)
        }

        var argument: String { resolved?.identifier ?? requested }

        enum Route: Equatable {
            case standard, ambiguous
            case application(URL)
        }

        /// Launch Services opens an installation. It can choose between processes of
        /// that installation without guessing which process should receive input.
        func route(fields: [String: Any], copies: (String) -> [URL?]) -> Route {
            guard let resolved, fields.count == 2, fields["app"] as? String == resolved.identifier,
                fields["activate"] as? Bool == true
            else { return .standard }
            guard copies(resolved.identifier).allSatisfy({ $0 == resolved.url }) else { return .ambiguous }
            return .application(resolved.url)
        }

        /// Only an untouched request can fall through to the normal launcher.
        @MainActor func activateIfExact(fields: [String: Any], valid: () -> Bool) async -> SkydiveOutcome? {
            let destination = route(fields: fields) { identifier in
                NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
                    .filter { !$0.isTerminated }
                    .map { $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL }
            }
            switch destination {
            case .standard: return nil
            case .ambiguous:
                return .retryableObservation("AMBIGUOUS_TARGET Running copies could not be linked to one installation.")
            case .application(let url):
                let config = NSWorkspace.OpenConfiguration()
                config.activates = true
                config.allowsRunningApplicationSubstitution = false
                config.promptsUserIfNeeded = false
                guard valid(), !Task.isCancelled else {
                    return .retryableObservation("Instruction changed before activation. Nothing launched.")
                }
                do {
                    let app = try await NSWorkspace.shared.openApplication(at: url, configuration: config)
                    let title = try await SkydiveDesktop.waitForActivation {
                        guard app == NSWorkspace.shared.frontmostApplication else { return nil }
                        return foregroundName()
                    }
                    guard let title else {
                        return .delivered("macOS accepted the launch. Check the foreground before interacting.")
                    }
                    return .verified("\(title) is in the foreground.")
                } catch {
                    return .uncertain(
                        "Could not verify application activation. Check the foreground before continuing.")
                }
            }
        }

        func matches(identifier: String?, url: URL?, title: String?) -> Bool {
            if let resolved {
                return identifier == resolved.identifier && url == resolved.url
            }
            if requested.hasPrefix("/") {
                return URL(fileURLWithPath: requested).resolvingSymlinksInPath().standardizedFileURL == url
            }
            guard let token = key(requested) else { return false }
            return identifier.flatMap(key) == token || title.flatMap(key) == token
        }

        @MainActor func foregroundName() -> String? {
            guard let app = NSWorkspace.shared.frontmostApplication, app.isActive, !app.isTerminated,
                matches(
                    identifier: app.bundleIdentifier, url: app.bundleURL?.resolvingSymlinksInPath().standardizedFileURL,
                    title: app.localizedName)
            else { return nil }
            return app.localizedName ?? app.bundleIdentifier
        }
    }

    private static let browsers: Set<String> = [
        "浏览器", "瀏覽器", "默认浏览器", "預設瀏覽器", "网页浏览器", "系统浏览器", "默认网页浏览器",
        "browser", "webbrowser", "defaultbrowser", "defaultwebbrowser", "systembrowser", "systemdefaultbrowser",
        "系统默认浏览器", "系統預設瀏覽器",
    ]

    static func requestsDefaultBrowser(_ name: String) -> Bool {
        key(name).map(browsers.contains) == true
    }
    private static let known: [String: String] = [
        "微信": "com.tencent.xinWeChat", "wechat": "com.tencent.xinWeChat", "weixin": "com.tencent.xinWeChat",
        "飞书": "com.larksuite.larkApp", "飛書": "com.larksuite.larkApp", "lark": "com.larksuite.larkApp",
        "larksuite": "com.larksuite.larkApp", "feishu": "com.larksuite.larkApp",
        "企业微信": "com.tencent.WeWorkMac", "wecom": "com.tencent.WeWorkMac",
        "企微": "com.tencent.WeWorkMac", "微信电脑版": "com.tencent.xinWeChat",
        "qq": "com.tencent.qq", "腾讯qq": "com.tencent.qq",
        "钉钉": "com.alibaba.DingTalkMac", "钉钉电脑版": "com.alibaba.DingTalkMac",
        "网易云音乐": "com.netease.163music", "网易云": "com.netease.163music",
        "腾讯会议": "com.tencent.meeting", "腾讯视频": "com.tencent.tenvideo",
        "vscode": "com.microsoft.VSCode", "vs代码": "com.microsoft.VSCode",
        "谷歌": "com.google.Chrome", "谷歌浏览器": "com.google.Chrome", "谷歌chrome": "com.google.Chrome",
        "火狐": "org.mozilla.firefox", "微软edge": "com.microsoft.edgemac",
        "chrome": "com.google.Chrome", "googlechrome": "com.google.Chrome",
        "safari": "com.apple.Safari", "safari浏览器": "com.apple.Safari",
        "firefox": "org.mozilla.firefox", "火狐浏览器": "org.mozilla.firefox",
        "edge": "com.microsoft.edgemac", "微软浏览器": "com.microsoft.edgemac",
        "备忘录": "com.apple.Notes", "notes": "com.apple.Notes", "邮件": "com.apple.mail", "mail": "com.apple.mail",
        "访达": "com.apple.finder", "finder": "com.apple.finder", "日历": "com.apple.iCal",
        "计算器": "com.apple.calculator", "文本编辑": "com.apple.TextEdit", "终端": "com.apple.Terminal",
        "提醒事项": "com.apple.reminders", "信息": "com.apple.MobileSMS", "系统设置": "com.apple.systempreferences",
        "音乐": "com.apple.Music", "地图": "com.apple.Maps", "照片": "com.apple.Photos",
    ]

    static func key(_ raw: String) -> String? {
        guard raw.count <= 140, !raw.contains("/"), !raw.contains("\\"), !raw.contains(":"),
            !raw.contains(".."), raw.rangeOfCharacter(from: .controlCharacters) == nil
        else { return nil }
        var value = raw.folding(
            options: [.caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")
        )
        .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "。！？.!?，,「」“”\"")))
        if value.hasSuffix(".app") { value.removeLast(4) }
        value.removeAll(where: \.isWhitespace)
        return value.isEmpty ? nil : value
    }

    static func match(_ key: String, in apps: some Sequence<Candidate>) -> Candidate? {
        var match: Candidate?
        for app in apps where app.aliases.contains(key) {
            guard match == nil else { return nil }
            match = app
        }
        return match
    }

    /// Resolve against processes, not installed copies. Two instances of the
    /// same bundle or an alias shared with a different app are both ambiguous.
    struct Owner {
        let pid: pid_t
        let name: String?
        let identifier: String?
        private let installation: URL?
        private let aliases: Set<String>

        init(_ pid: pid_t, _ name: String?, identifier: String? = nil, candidate: Candidate? = nil) {
            self.pid = pid
            self.name = name
            self.identifier = identifier
            installation = candidate?.identifier == identifier ? candidate?.url : nil
            var aliases = Set<String>()
            if let candidate, candidate.identifier == identifier {
                aliases = candidate.aliases
                // Bundle identifiers must match in full, including a trailing ".app".
                if let token = key(candidate.identifier) { aliases.remove(token) }
            }
            if let token = name.flatMap(key) { aliases.insert(token) }
            self.aliases = aliases
        }

        static func unique(_ target: String, in owners: [Self]) -> Self? {
            resolve(target, in: owners, foregroundPID: nil)
        }

        /// Only a foreground action can use the active instance to distinguish
        /// processes of the very same installation. A name alone is insufficient.
        static func resolve(_ target: String, in owners: [Self], foregroundPID: pid_t?) -> Self? {
            guard let token = key(target), token != "*" else { return nil }
            let requested = known[token] ?? target
            var match: Self?
            for owner in owners
            where owner.aliases.contains(token)
                || owner.identifier?.caseInsensitiveCompare(requested) == .orderedSame
            {
                if let previous = match {
                    guard let foregroundPID, let installation = previous.installation,
                        owner.installation == installation, owner.identifier == previous.identifier
                    else { return nil }
                    if owner.pid == foregroundPID { match = owner }
                } else {
                    match = owner
                }
            }
            if let foregroundPID, match?.pid != foregroundPID { return nil }
            return match
        }
    }

    /// Read bundle strings once per running application. NSRunningApplication
    /// equality tracks a process lifetime, including when macOS recycles a PID.
    @MainActor private static var running = [NSRunningApplication: Owner]()

    @MainActor static func owners() -> [Owner] {
        var current = [NSRunningApplication: Owner]()
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular && !app.isTerminated {
            current[app] =
                running[app]
                ?? Owner(
                    app.processIdentifier, app.localizedName, identifier: app.bundleIdentifier,
                    candidate: app.bundleURL.flatMap(Candidate.init))
        }
        running = current
        return Array(current.values)
    }

    /// MCP expects a running app name. Confirm that the replacement still
    /// identifies the same process, even when a bundle ID was unambiguous.
    @MainActor
    static func runningName(for target: String) -> String? {
        let apps = owners()
        guard let owner = Owner.unique(target, in: apps), let name = owner.name,
            Owner.unique(name, in: apps)?.pid == owner.pid
        else { return nil }
        return name
    }

    @MainActor
    static func resolve(_ target: String) async -> Candidate? {
        if let association = Association(target) {
            return association.handler().flatMap(Candidate.init)
        }
        guard let token = key(target) else { return nil }
        let workspace = NSWorkspace.shared
        // Asking Launch Services for an HTTPS handler never opens the URL or makes a request.
        if browsers.contains(token) {
            guard let scheme = URL(string: "https://example.invalid/") else { return nil }
            return workspace.urlForApplication(toOpen: scheme).flatMap(Candidate.init)
        }
        let identifier = known[token] ?? target
        if identifier.contains("."),
            let location = workspace.urlForApplication(withBundleIdentifier: identifier),
            let app = Candidate(location), app.identifier.caseInsensitiveCompare(identifier) == .orderedSame
        {
            return app
        }
        let running = workspace.runningApplications.compactMap { $0.activationPolicy == .regular ? $0.bundleURL : nil }
        let apps = await Catalog.shared.lookup(running: running)
        return match(token, in: apps.values)
    }

    /// A short-lived native index never walks user documents or caches AX labels.
    static func prepareCatalog() async {
        _ = await Catalog.shared.lookup(running: [])
    }

    /// Guide search uses exact localized bundle names, never launch defaults or URL handlers.
    static func installed(named query: String) async -> Candidate? {
        guard let token = key(query) else { return nil }
        let apps = await Catalog.shared.lookup(running: [])
        return match(token, in: apps.values)
    }

    /// Only standard application roots. Do not descend into bundles or scan documents.
    static func installedURLs() -> [URL] {
        let roots = ["/Applications", "/System/Applications", NSHomeDirectory() + "/Applications"]
        var locations = [URL]()
        for root in roots {
            guard
                let items = FileManager.default.enumerator(
                    at: URL(fileURLWithPath: root, isDirectory: true),
                    includingPropertiesForKeys: [.isApplicationKey],
                    options: [.skipsHiddenFiles, .skipsPackageDescendants])
            else { continue }
            for case let item as URL in items {
                if Task.isCancelled { return [] }
                if items.level >= 3 { items.skipDescendants() }
                guard item.pathExtension.lowercased() == "app" else { continue }
                items.skipDescendants()
                locations.append(item)
            }
        }
        return locations
    }

    private actor Catalog {
        static let shared = Catalog()
        private var cached: [URL: Candidate] = [:]
        private var expires = ContinuousClock.now

        func lookup(running: [URL]) -> [URL: Candidate] {
            if ContinuousClock.now >= expires {
                var apps: [URL: Candidate] = [:]
                for item in installedURLs() {
                    if Task.isCancelled { return [:] }
                    if let candidate = Candidate(item) { apps[candidate.url] = candidate }
                }
                if Task.isCancelled { return [:] }
                cached = apps
                expires = .now + .seconds(30)
            }
            var apps = cached
            for location in running where apps[location] == nil {
                if let candidate = Candidate(location) { apps[candidate.url] = candidate }
            }
            return apps
        }
    }
}
