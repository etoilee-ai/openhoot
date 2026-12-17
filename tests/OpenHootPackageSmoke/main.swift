import Darwin
import Foundation
import OpenHootDesktop
import OpenHootInterface
import OpenHootTestSupport

func signature(_ binary: URL, desktopApp: Bool) throws {
    let description = try run("/usr/bin/codesign", ["--display", "--verbose=4", binary.path])
    try require(
        String(decoding: description, as: UTF8.self).contains("runtime"), "Hardened runtime missing")
    let data = try run(
        "/usr/bin/codesign", ["--display", "--entitlements", "-", "--xml", binary.path])
    // codesign writes its executable diagnostic on stderr alongside the XML.
    let text = String(decoding: data, as: UTF8.self)
    var entitlements: [String: Any] = [:]
    if let start = text.range(of: "<?xml"),
        let end = text.range(of: "</plist>", range: start.lowerBound..<text.endIndex)
    {
        entitlements =
            try PropertyListSerialization.propertyList(
                from: Data(text[start.lowerBound..<end.upperBound].utf8), format: nil) as! [String: Any]
    }
    let expected = desktopApp ? ["com.apple.security.device.audio-input"] : []
    try require(Set(entitlements.keys) == Set(expected), "Unexpected signing entitlements")
    for key in expected {
        try require(entitlements[key] as? Bool == true, "Missing signing entitlement \(key)")
    }
}

func checkUpdater(_ app: URL, appBinary: URL, arch: String) throws {
    let commands = String(decoding: try run("/usr/bin/otool", ["-l", appBinary.path]), as: UTF8.self)
        .components(separatedBy: "Load command ")
    try require(
        commands.contains {
            $0.contains("LC_LOAD_WEAK_DYLIB") && $0.contains("@rpath/Sparkle.framework/Versions/B/Sparkle")
        },
        "App must weak-link Sparkle so ad hoc builds can launch")
    try require(
        commands.contains { $0.contains("LC_RPATH") && $0.contains("@executable_path/../Frameworks") },
        "App cannot locate the bundled updater")
    let info = try object(Data(contentsOf: app.appendingPathComponent("Contents/Resources/build-info.json")))
    let plist =
        try PropertyListSerialization.propertyList(
            from: Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")), format: nil) as! [String: Any]
    let environment = ProcessInfo.processInfo.environment
    guard environment["OPENHOOT_VERIFY_ONLY"] != "true",
        let base = environment["OPENHOOT_UPDATE_BASE_URL"], !base.isEmpty
    else {
        try require(!plist.keys.contains { $0.hasPrefix("SU") }, "Unexpected update settings in an offline build")
        return
    }
    let channel = info["releaseChannel"] as? String
    try require(channel == "stable" || channel == "preview", "Updater configured outside a release")
    let expected = channel == "stable" ? "production" : "preview"
    let platform = arch == "arm64" ? "arm64" : "x64"
    try require(
        plist["OpenHootEnvironment"] as? String == expected && base.hasPrefix("https://")
            && plist["SUFeedURL"] as? String == "\(base)/macos/\(platform)/appcast.xml",
        "Update feed does not match the release channel and architecture")
    guard let key = plist["SUPublicEDKey"] as? String,
        key == environment["OPENHOOT_SPARKLE_PUBLIC_KEY"], Data(base64Encoded: key)?.count == 32
    else { throw TestFailure("Incorrect update signing key") }
    try require(
        plist["SUEnableAutomaticChecks"] as? Bool == true && plist["SUAutomaticallyUpdate"] as? Bool == true
            && plist["SUScheduledCheckInterval"] as? Int == 86_400
            && plist["SUEnableSystemProfiling"] as? Bool == false && plist["SUSendProfileInfo"] as? Bool == false,
        "Unexpected update schedule or system profile settings")
}

@MainActor func smoke() throws {
    let files = FileManager.default
    let root = URL(fileURLWithPath: CommandLine.arguments[1])
    let archive = URL(fileURLWithPath: CommandLine.arguments[2])
    let arch = String(decoding: try run("/usr/bin/uname", ["-m"]), as: UTF8.self).trimmingCharacters(
        in: .whitespacesAndNewlines)
    let scratch = files.temporaryDirectory.appendingPathComponent("openhoot-package-\(UUID())")
    try files.createDirectory(at: scratch, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: scratch) }
    let relocated = scratch.appendingPathComponent("Applications with spaces")
    try files.createDirectory(at: relocated, withIntermediateDirectories: true)
    _ = try run("/usr/bin/ditto", ["-x", "-k", archive.path, relocated.path])
    let apps = try files.contentsOfDirectory(atPath: relocated.path).filter { $0.hasSuffix(".app") }
    try require(apps == ["OpenHoot.app"], "Expected only OpenHoot.app in the archive")
    let app = relocated.appendingPathComponent("OpenHoot.app")
    let executables = try files.contentsOfDirectory(atPath: app.appendingPathComponent("Contents/MacOS").path)
    try require(
        executables.sorted() == [
            "OpenHoot", "OpenHootCore", "OpenHootPolish", "agent-desktop", "agent-desktop-macos-helper",
        ],
        "Unexpected executable names in the app")
    let resourceNames = try files.contentsOfDirectory(atPath: app.appendingPathComponent("Contents/Resources").path)
    try require(
        resourceNames.filter { $0.hasSuffix(".bundle") }.sorted()
            == ["OpenHootConfiguration.bundle", "OpenHootKit.bundle", "OpenHootPageRendering.bundle"],
        "Unexpected resource bundle names in the app")
    let core = app.appendingPathComponent("Contents/MacOS/OpenHootCore")
    let appBinary = app.appendingPathComponent("Contents/MacOS/OpenHoot")
    let polish = app.appendingPathComponent("Contents/MacOS/OpenHootPolish")
    let agent = app.appendingPathComponent("Contents/MacOS/agent-desktop")
    let agentHelper = app.appendingPathComponent("Contents/MacOS/agent-desktop-macos-helper")
    let framework = app.appendingPathComponent("Contents/Frameworks/Sparkle.framework")
    let version = framework.appendingPathComponent("Versions/B")
    for directory in [framework, version] {
        let names = try files.contentsOfDirectory(atPath: directory.path)
        try require(
            Set(names).isDisjoint(with: ["Headers", "PrivateHeaders", "Modules", "XPCServices"]),
            "Sparkle contains developer files or sandbox services")
    }
    let updater = version.appendingPathComponent("Updater.app")
    let autoupdate = version.appendingPathComponent("Autoupdate")
    for binary in [
        appBinary, core, polish, agent, agentHelper, version.appendingPathComponent("Sparkle"), autoupdate,
        updater.appendingPathComponent("Contents/MacOS/Updater"),
    ] {
        let actual = try run("/usr/bin/lipo", ["-archs", binary.path])
        try require(
            String(decoding: actual, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                == arch, "Binary architecture mismatch")
    }
    _ = try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path])
    try signature(app, desktopApp: true)
    for code in [core, polish, agent, agentHelper, framework, updater, autoupdate] {
        try signature(code, desktopApp: false)
    }
    for binary in [agent, agentHelper] {
        try require(
            files.isExecutableFile(atPath: binary.path), "Missing executable bit on \(binary.lastPathComponent)")
        _ = try run("/usr/bin/codesign", ["--verify", "--strict", binary.path])
    }
    try checkUpdater(app, appBinary: appBinary, arch: arch)
    // Exercise dyld after relocation without opening a window or starting Sparkle.
    _ = try run(
        appBinary.path, ["--render-cues", scratch.appendingPathComponent("cues").path], timeout: 20)
    guard let entries = files.enumerator(at: app, includingPropertiesForKeys: nil) else {
        throw TestFailure("App missing")
    }
    let polishVersion = try run(polish.path, ["--version"])
    try require(
        String(decoding: polishVersion, as: UTF8.self).contains("build 12948"),
        "Bundled local polish runtime does not report the pinned build")
    let speechResources = app.appendingPathComponent("Contents/Resources/OpenHootKit.bundle")
    guard let vad = Bundle(url: speechResources)?.url(forResource: "silero-vad-v6.2-F32", withExtension: "gguf")
    else { throw TestFailure("Missing local speech detector") }
    let vadHash = try run("/usr/bin/shasum", ["-a", "256", vad.path])
    try require(
        String(decoding: vadHash, as: UTF8.self).hasPrefix(
            "0d871a800c420fdd5d1b17a3aea4296d1c39608f0ff4a9295eb76457eb1c88e6 "),
        "Local speech detector checksum mismatch")
    let uiResources = app.appendingPathComponent(
        "Contents/Resources/OpenHootPageRendering.bundle")
    let uiBundle = Bundle(url: uiResources)
    guard let tailwind = uiBundle?.url(forResource: "tailwind-browser", withExtension: "js"),
        let license = uiBundle?.url(forResource: "TAILWIND-LICENSE", withExtension: "txt")
    else {
        throw TestFailure("GenerativeUI rendering resources or license missing")
    }
    try require(try Data(contentsOf: tailwind).count > 1000, "GenerativeUI styling runtime empty")
    let tailwindHash = try run("/usr/bin/shasum", ["-a", "256", tailwind.path])
    try require(
        String(decoding: tailwindHash, as: UTF8.self).hasPrefix(
            "2d0753619d37bb4452761b874ffc6ae6429e9e051eb26f44c5ac83c7362fc7b1 "),
        "Bundled Tailwind differs from the pinned SDK runtime")
    try require(
        try String(contentsOf: license, encoding: .utf8).contains("MIT"), "Tailwind license missing")
    for case let entry as URL in entries {
        try require(
            !["node", "node_modules", "tests"].contains(entry.lastPathComponent)
                && !entry.lastPathComponent.contains(".env"),
            "Unexpected bundled file: \(entry.lastPathComponent)")
        try require(
            !["js", "mjs", "cjs", "ts"].contains(entry.pathExtension)
                || entry.resolvingSymlinksInPath() == tailwind.resolvingSymlinksInPath(),
            "Only the pinned GenerativeUI browser styling asset may ship as standalone JavaScript")
    }
    let home = scratch.appendingPathComponent("user home")
    try files.createDirectory(at: home, withIntermediateDirectories: true)
    try Data("OPENHOOT_STRATEGY=poll:4321\n".utf8).write(to: home.appendingPathComponent(".env"))
    let port = try unusedPort()
    // Replace the test process environment so CoreProcess gets exactly the isolated launch inputs.
    let environment = [
        "HOME": home.path, "OPENHOOT_HOME": home.path, "OPENHOOT_PORT": String(port),
        "TMPDIR": scratch.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    ]
    for key in ProcessInfo.processInfo.environment.keys { unsetenv(key) }
    for (key, value) in environment { setenv(key, value, 1) }
    // Only query the relocated CLI version. Running the clipboard helper can affect the user's clipboard.
    let agentVersion = try run(agent.path, ["--version"])
    try require(
        String(decoding: agentVersion, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            == "agent-desktop 1.4.1", "Bundled agent-desktop version mismatch")
    let bundle = try { () throws -> Bundle in
        guard let bundle = Bundle(url: app) else { throw TestFailure("Relocated bundle missing") }
        return bundle
    }()
    let runtime = CoreRuntime(bundle: bundle, environment: environment, homeDirectory: home)!
    try require(
        runtime.executablePath == core.path && runtime.directory.hasPrefix(app.path + "/"),
        "Core escaped installed bundle")
    try require(
        runtime.envFile == home.appendingPathComponent(".env").path, "Config escaped test home")
    // Finder, Launchpad and permission prompts show this icon; the plist must name a shipped file.
    try require(
        bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String == "AppIcon"
            && bundle.url(forResource: "AppIcon", withExtension: "icns") != nil, "App icon missing")
    // Permission prompts read Info.plist in the language macOS prefers: English base, Chinese in zh-Hans.
    let baseInfo = bundle.infoDictionary ?? [:]
    try require(baseInfo["CFBundleExecutable"] as? String == "OpenHoot", "Incorrect app executable")
    let usageKeys = Set(baseInfo.keys.filter { $0.hasSuffix("UsageDescription") })
    try require(
        bundle.developmentLocalization == "en"
            && Set(bundle.localizations).isSuperset(of: ["en", "zh-Hans"]),
        "Permission prompts are not localized")
    try require(usageKeys == ["NSMicrophoneUsageDescription"], "Unexpected permission prompts")
    for localization in ["en", "zh-Hans"] {
        guard
            let url = bundle.url(
                forResource: "InfoPlist", withExtension: "strings", subdirectory: nil,
                localization: localization),
            let strings = try PropertyListSerialization.propertyList(
                from: Data(contentsOf: url), format: nil) as? [String: String]
        else { throw TestFailure("\(localization) permission prompts missing") }
        // Only prompts: a localized CFBundleName would hide the OpenHoot Dev name of local builds.
        try require(
            Set(strings.keys) == usageKeys, "\(localization) permission prompts do not match Info.plist")
        for key in usageKeys {
            let value = strings[key] ?? ""
            try require(
                value.contains("OpenHoot"), "Incorrect app name in \(localization) prompt")
            let base = baseInfo[key] as? String
            let translated = localization == "en" ? value == base : !value.isEmpty && value != base
            try require(translated, "\(localization) \(key) is not translated")
        }
    }
    // Stable shows the plain OpenHoot badge; preview and local builds the red OpenHoot Preview badge.
    let buildEnvironment = bundle.object(forInfoDictionaryKey: "OpenHootEnvironment") as? String
    try require(
        ["development", "preview", "production"].contains(buildEnvironment ?? ""),
        "Build environment missing")
    // macOS keeps permissions per bundle ID.
    let identity =
        buildEnvironment == "development"
        ? ("ai.adastralab.openhoot.dev", "OpenHoot Dev") : ("ai.adastralab.openhoot", "OpenHoot")
    try require(bundle.bundleIdentifier == identity.0, "Bundle identity changed")
    try require(
        bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String == identity.1
            && bundle.object(forInfoDictionaryKey: "CFBundleName") as? String == identity.1,
        "App name does not match the build environment")
    try require(
        bundle.object(forInfoDictionaryKey: "CFBundleURLTypes") == nil, "Retired sign-in callback is still registered")
    let iconVariant = buildEnvironment == "production" ? "Stable" : "Preview"
    let icon = root.appendingPathComponent("assets/brand/AppIcon-\(iconVariant).icns")
    try require(
        try Data(contentsOf: bundle.url(forResource: "AppIcon", withExtension: "icns")!)
            == Data(contentsOf: icon), "App icon does not match the release channel")
    let resources = app.appendingPathComponent("Contents/Resources/OpenHootConfiguration.bundle")
    guard let configuration = Bundle(url: resources) else {
        throw TestFailure("Installed configuration bundle missing")
    }
    for name in ["icon", "mark"] {
        let file = "\(name).svg"
        guard let packaged = configuration.url(forResource: name, withExtension: "svg") else {
            throw TestFailure("Bundled artwork missing \(file)")
        }
        try require(
            try Data(contentsOf: packaged) == Data(contentsOf: root.appendingPathComponent("assets/brand/svg/\(file)")),
            "Bundled artwork does not match \(file)")
    }
    // The App stays in the Dock; either key would hide it there and in the app switcher.
    for key in ["LSUIElement", "LSBackgroundOnly"] {
        try require(bundle.object(forInfoDictionaryKey: key) == nil, "\(key) hides the Dock icon")
    }
    for key in ["IslandNodePath", "IslandDemoDir", "IslandCorePath", "IslandBundledRuntime"] {
        try require(
            bundle.object(forInfoDictionaryKey: key) == nil, "Build-machine runtime path remains")
    }
    var hidden: [(URL, URL)] = []
    defer {
        for (original, moved) in hidden.reversed() { try? files.moveItem(at: moved, to: original) }
    }
    // Hide only this checkout's release resources. A fresh signer runner has no build directory.
    let product = root.appendingPathComponent("output/swift/\(arch)-apple-macosx/release")
    if files.fileExists(atPath: product.path) {
        for resource in try files.contentsOfDirectory(at: product, includingPropertiesForKeys: nil)
        where resource.pathExtension == "bundle" {
            let moved = resource.appendingPathExtension("smoke-hidden-\(UUID())")
            try files.moveItem(at: resource, to: moved)
            hidden.append((resource, moved))
        }
    }
    func launchedHealth(_ label: String, whileRunning: () throws -> Void = {}) throws -> [String: Any] {
        let launcher = CoreProcess(port: port, bundle: bundle)
        defer { launcher.stop(waitingUpTo: 8) }
        try require(launcher.launchIfNeeded() == nil, "Swift launcher could not start core")
        var health: [String: Any] = [:]
        try waitUntil(label, seconds: 15) {
            guard let response = try? http(port), let value = try? object(response.1) else {
                return false
            }
            health = value
            return true
        }
        try whileRunning()
        launcher.stop(waitingUpTo: 8)
        try require((try? TestSocket(port: port)) == nil, "Core did not stop")
        return health
    }
    let health = try launchedHealth("relocated core health") { try checkDiagnostics(port) }
    try require(
        health["ok"] as? Bool == true && health["backend"] as? String == "swift", "Incorrect backend")
    try require(health["strategy"] as? String == "poll:4321", "User config was not loaded")
    try require(
        health["detector"] is NSNull,
        "A relocated app must not activate a task provider")
    let tracing = health["requestTracing"] as? [String: Any]
    try require(
        tracing?["enabled"] as? Bool == (buildEnvironment == "development"),
        "Only a development app enables request logs by default")
    if buildEnvironment != "development" {
        try require(
            !files.fileExists(atPath: home.appendingPathComponent("runs/requests").path),
            "A release helper must not create a journal without opt-in")
    }
    let manifest = try object(Data(contentsOf: app.appendingPathComponent("Contents/Resources/build-info.json")))
    let runtimeInfo = health["runtimeInfo"] as? [String: Any]
    try require(runtimeInfo?["platform"] as? String == "desktop", "Helper must inherit its desktop product platform")
    try require(
        (runtimeInfo?["build"] as? NSDictionary)?.isEqual(to: manifest) == true,
        "Relocated helper must report the App's immutable build manifest")
    let restarted = try launchedHealth("restarted build metadata")
    try require(
        ((restarted["runtimeInfo"] as? [String: Any])?["build"] as? NSDictionary)?.isEqual(to: manifest) == true,
        "Restart must preserve build identity")
    // Restore build resources before removing the installed policy: fallback must remain forbidden.
    for (original, moved) in hidden.reversed() { try files.moveItem(at: moved, to: original) }
    hidden.removeAll()
    // Losing the installed page must not serve the checkout's copy, even with build resources available.
    guard let page = configuration.url(forResource: "debug", withExtension: "html") else {
        throw TestFailure("Installed debug page missing")
    }
    try files.removeItem(at: page)
    let missingPage = CoreProcess(port: port, bundle: bundle)
    defer { missingPage.stop(waitingUpTo: 8) }
    try require(missingPage.launchIfNeeded() == nil, "Missing page must not disable core")
    try waitUntil("core without debug page", seconds: 15) { (try? http(port).0) == 200 }
    let debugFailure = try http(port, path: "/debug")
    try require(debugFailure.0 == 500, "Missing debug page must fail explicitly")
    try require(
        try object(debugFailure.1)["error"] as? String
            == "Native debug page resource is missing or unreadable",
        "Missing debug page diagnostic")
    missingPage.stop(waitingUpTo: 8)
    try files.removeItem(at: resources)
    let failure = try run(
        core.path, [], environment: environment, directory: scratch, timeout: 5, expected: 1)
    try require(
        String(decoding: failure, as: UTF8.self).contains("Native policy resource is missing"),
        "Missing installed policy must fail")
    try files.moveItem(at: core, to: core.appendingPathExtension("missing"))
    let missing = CoreProcess(port: port, bundle: bundle)
    try require(
        missing.launchIfNeeded()?.text(in: .chinese).contains("找不到核心执行文件") == true,
        "Missing Swift helper must fail without backend fallback")
    print(
        "PASS relocated Swift App: architecture/signature/entitlements, no Node, empty home, config, no provider keys, HTML diagnostics, shutdown, missing page/policy/helper"
    )
}
do { try MainActor.assumeIsolated { try smoke() } } catch {
    fputs("Package smoke failed: \(error)\n", stderr)
    exit(1)
}
