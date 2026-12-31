import AppKit
import CoreAudio

/// Query client metadata on a background executor. Never open a device or inspect a browser tab.
package actor CallDetector {
    package init() {}

    package func activeApplications() -> Set<String> {
        guard let processes = try? AudioHardwareSystem.shared.processes else { return [] }
        return Set(
            processes.compactMap { process in
                guard let input = try? process.isRunningInput, input,
                    let pid = try? process.pid, pid > 1, pid != getpid()
                else { return nil }
                let bundle = (try? process.bundleID) ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
                return Self.owner(input: input, bundle: bundle, host: Self.host(pid: pid))
            })
    }

    private static let applications = [
        "us.zoom.xos", "com.microsoft.teams2", "com.microsoft.teams", "com.tinyspeck.slackmacgap",
        "com.electron.lark", "com.larksuite.larkApp", "com.tencent.meeting", "com.tencent.xinWeChat",
        "com.cisco.webexmeetingsapp", "com.cisco.webex2", "com.hnc.Discord", "com.apple.FaceTime",
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium",
        "com.microsoft.edgemac", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.apple.Safari", "com.apple.SafariTechnologyPreview", "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition", "org.mozilla.nightly", "com.brave.Browser",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "app.zen-browser.zen",
    ]

    private static func application(_ identifier: String) -> String? {
        let id = identifier.lowercased()
        return applications.first {
            let base = $0.lowercased()
            return id == base || id == base + ".audio" || id == base + ".helper"
                || id.hasPrefix(base + ".helper.")
        }
    }

    static func owner(input: Bool, bundle: String?, host: String? = nil) -> String? {
        guard input else { return nil }
        let id = bundle?.lowercased() ?? ""
        guard !id.hasPrefix("ai.adastralab.openhoot"), !id.hasPrefix("openhoot") else { return nil }
        if let host { return application(host) }
        if let app = application(id) { return app }
        // launchd can own the shared WebKit service. Never attribute it to a running Safari
        // instance without evidence. A generic web voice prompt needs no guessed app identity.
        if id == "com.apple.webkit.gpu" || id == "com.apple.webkit.webcontent" {
            return "com.apple.WebKit"
        }
        return nil
    }

    // Chromium audio services and Lark's helpers can have a different (or missing) bundle ID.
    // Prefer the outer application containing their executable, then a direct parent for XPC.
    private static func host(pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            let executable = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if let id = enclosingApplication(of: executable) { return id }
        }
        if let id = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier,
            application(id) != nil || id.lowercased().hasPrefix("ai.adastralab.openhoot")
        {
            return id
        }
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout.size(ofValue: info))
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size, info.pbsi_ppid > 1 else { return nil }
        return NSRunningApplication(processIdentifier: pid_t(info.pbsi_ppid))?.bundleIdentifier
    }

    static func enclosingApplication(of executable: String) -> String? {
        guard let suffix = executable.range(of: ".app/Contents/") else { return nil }
        return Bundle(path: String(executable[..<suffix.lowerBound]) + ".app")?.bundleIdentifier
    }
}
