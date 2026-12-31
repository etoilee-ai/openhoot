import AppKit
import CoreAudio
import OpenHootInterface

/// Query client metadata on a background executor. Never open a device or inspect a browser tab.
package actor CallDetector {
    package init() {}

    private var observedApp: (owner: String, app: NSRunningApplication)?

    package func snapshot(tracking owner: String?) -> CallSnapshot? {
        guard let processes = try? AudioHardwareSystem.shared.processes,
            let device = AudioInputHardware.defaultInput, device != kAudioObjectUnknown
        else { return nil }
        var inputs = Set<String>()
        for process in processes {
            guard let input = try? process.isRunningInput else { return nil }
            guard input else { continue }
            guard let pid = try? process.pid else { return nil }
            guard pid > 1, pid != getpid() else { continue }
            let bundle = (try? process.bundleID) ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
            let host = Self.host(pid: pid)
            guard host != nil || bundle?.isEmpty == false else { return nil }
            if let app = Self.owner(input: true, bundle: bundle, host: host) { inputs.insert(app) }
        }

        var controls: [String: CallSnapshot.Control] = [:]
        let candidates = owner.map { [$0] } ?? inputs.sorted()
        if observedApp?.owner != owner { observedApp = nil }
        let deadline = ContinuousClock.now + .milliseconds(100)
        for id in candidates {
            var apps = NSRunningApplication.runningApplications(withBundleIdentifier: id)
            if id == "com.microsoft.teams2" {
                apps += NSRunningApplication.runningApplications(withBundleIdentifier: id + ".modulehost")
            }
            if id == owner {
                if let app = apps.first {
                    observedApp = (id, app)
                } else if observedApp?.app.isTerminated == true, !inputs.contains(id) {
                    // Losing a helper or failing to find an app is not proof that the app quit.
                    controls[id] = .gone
                }
            }
            for app in apps.prefix(2) where ContinuousClock.now < deadline {
                guard let hint = CallControls.read(owner: id, pid: app.processIdentifier, until: deadline) else {
                    continue
                }
                controls[id] = hint
                if hint == .live { break }
            }
        }
        return CallSnapshot(inputs, controls: controls, device: device)
    }

    private static let applications: [String: String] = {
        let native = [
            "com.tinyspeck.slackmacgap", "com.electron.lark", "com.larksuite.larkApp",
            "com.tencent.meeting", "com.tencent.tencentmeeting", "com.hnc.Discord", "com.apple.FaceTime",
            "net.whatsapp.WhatsApp", "com.gather.gather", "com.electron.uberconference", "com.electron.dialpad",
            "io.aircall.phone", "io.aircall.workspace", "app.tuple.app", "com.clickup.desktop-app",
        ]
        let ids = CallSnapshot.adoptable.union(native).union(CallSnapshot.browsers).subtracting(["com.apple.WebKit"])
        var result = Dictionary(uniqueKeysWithValues: ids.map { ($0.lowercased(), $0) })
        result["com.microsoft.teams2.modulehost"] = "com.microsoft.teams2"
        result["com.openai.atlas.web.helper"] = "com.openai.atlas"
        return result
    }()

    private static func application(_ identifier: String) -> String? {
        let id = identifier.lowercased()
        if let exact = applications[id] { return exact }
        if let helper = id.range(of: ".helper.") {
            let parent = String(id[..<helper.lowerBound])
            return applications[parent] ?? applications[parent + ".helper"]
        }
        for suffix in [".audio", ".helper"] where id.hasSuffix(suffix) {
            return applications[String(id.dropLast(suffix.count))]
        }
        return nil
    }

    static func owner(input: Bool, bundle: String?, host: String? = nil) -> String? {
        guard input else { return nil }
        let id = bundle?.lowercased() ?? ""
        guard !id.hasPrefix("ai.adastralab.openhoot"), !id.hasPrefix("openhoot") else { return nil }
        if let host, !isWebKitService(host) { return application(host) }
        if let app = application(id) { return app }
        // launchd can own the shared WebKit service. Never attribute it to a running Safari
        // instance without evidence. A generic web voice prompt needs no guessed app identity.
        if isWebKitService(id) {
            return "com.apple.WebKit"
        }
        return nil
    }

    private static func isWebKitService(_ id: String) -> Bool {
        ["com.apple.webkit.gpu", "com.apple.webkit.webcontent"].contains(id.lowercased())
    }

    // Chromium audio services and Lark's helpers can have a different (or missing) bundle ID.
    // Prefer the outer application containing their executable, then a direct parent for XPC.
    private static func host(pid: pid_t) -> String? {
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        if proc_pidpath(pid, &path, UInt32(path.count)) > 0 {
            let executable = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if let id = enclosingApplication(of: executable), !isWebKitService(id) { return id }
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
