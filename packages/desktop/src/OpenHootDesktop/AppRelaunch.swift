import Carbon
import Foundation
import OpenHootConfiguration

/// Opens this App again once the current process has exited, the way Sparkle does after an
/// update: a detached shell waits for this PID, then LaunchServices opens the same bundle. The
/// caller quits through `NSApplication.terminate`, so the core is stopped as on any quit. The
/// relaunched App inherits this App's environment minus the defaults it resolves for itself.
package enum AppRelaunch {
    package enum Failure: Error { case notAnApp }

    /// A development bundle may have several registered copies. When Privacy & Security
    /// asks this instance to quit, arrange to reopen this exact path after teardown.
    @MainActor package static func handleSettingsQuit() {
        guard Bundle.main.object(forInfoDictionaryKey: "OpenHootEnvironment") as? String == "development",
            let event = NSAppleEventManager.shared().currentAppleEvent,
            event.eventClass == kCoreEventClass, event.eventID == kAEQuitApplication,
            event.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason)) == nil,
            let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value, pid > 0
        else { return }
        guard let sender = RuntimeLease.Owner.process(pid), isPrivacySettings(sender.executable) else { return }
        try? schedule()
    }

    static func isPrivacySettings(_ executable: String) -> Bool {
        executable
            == "/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/Contents/MacOS/SecurityPrivacyExtension"
            || executable == "/System/Applications/System Settings.app/Contents/MacOS/System Settings"
    }

    /// Gives up after 60 s, so a quit that never completes does not leave a second OpenHoot waiting.
    private static let script = """
        i=0
        while kill -0 "$1" 2>/dev/null; do
          i=$((i + 1))
          [ "$i" -gt 600 ] && exit 1
          /bin/sleep 0.1
        done
        exec /usr/bin/open "$2"
        """

    @MainActor package static func schedule(
        bundle: Bundle = .main, environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws {
        // Test hosts and `swift run` have no App bundle for LaunchServices to open.
        guard bundle.bundleURL.pathExtension == "app" else { throw Failure.notAnApp }
        // The foreground launcher waits for this app to quit and owns the replacement too.
        if let console = DesktopLaunch.devConsole {
            try console.requestRelaunch()
            return
        }
        let waiter = Process()
        waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
        waiter.arguments = [
            "-c", script, "openhoot-relaunch", String(ProcessInfo.processInfo.processIdentifier),
            bundle.bundleURL.path,
        ]
        waiter.environment = OpenHootEnvironment.withoutAppDefaults(environment)
        waiter.standardInput = FileHandle.nullDevice
        waiter.standardOutput = FileHandle.nullDevice
        waiter.standardError = FileHandle.nullDevice
        try waiter.run()
    }
}
