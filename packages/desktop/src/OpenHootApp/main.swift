import AppKit
import OpenHootClient
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import OpenHootViews

// `--check-screen-recording` answers whether a new launch has screen recording and exits, before
// any of the App starts (`PermissionProbe`).
PermissionProbe.answerIfAsked()

// The Dev app must remove its own login item. Exit before opening a window or starting a helper.
if CommandLine.arguments.dropFirst().elementsEqual(["--reset-dev-login-item"]) {
    do {
        try LoginItem.resetForOnboarding(
            bundleID: Bundle.main.bundleIdentifier,
            environment: Bundle.main.object(forInfoDictionaryKey: "OpenHootEnvironment") as? String,
            read: { LoginItem.status }, unregister: { try LoginItem.set(false) })
        exit(0)
    } catch {
        FileHandle.standardError.write(Data("Could not reset the OpenHoot Dev login item: \(error)\n".utf8))
        exit(1)
    }
}

// `--render-cues <directory>` writes the sound cues as WAV files and exits: the check for cues that
// nobody is awake to listen to.
if let flag = CommandLine.arguments.firstIndex(of: "--render-cues"),
    CommandLine.arguments.count > flag + 1
{
    let directory = URL(fileURLWithPath: CommandLine.arguments[flag + 1])
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    for (sound, data) in Sounds.renderedCues() {
        try data.write(to: directory.appendingPathComponent("\(sound.rawValue).wav"))
    }
    exit(0)
}

let application = NSApplication.shared
application.appearance = NSAppearance(named: .aqua)
do {
    try DesktopLaunch.connectDevConsole()
    DesktopLaunch.devConsole?.onDisconnect {
        Task { @MainActor in NSApp.terminate(nil) }
    }
} catch {
    FileHandle.standardError.write(Data("Could not connect to the OpenHoot Dev terminal: \(error)\n".utf8))
    exit(1)
}
let instance: AppInstance
do {
    try DesktopLaunch.prepareEnvironment()
    guard let claimed = try AppInstance.claim() else {
        DesktopLaunch.devConsole?.reportExit(.duplicate)
        exit(0)
    }
    instance = claimed
} catch {
    let alert = NSAlert()
    alert.messageText = "OpenHoot could not start"
    alert.informativeText = error.localizedDescription
    alert.runModal()
    DesktopLaunch.devConsole?.reportExit(.startupFailed)
    exit(1)
}
// Only the primary desktop instance initializes settings, before any capture or subscription checks.
AppPreferences.applyProofreadingDefaults()
let controller = AppController()
controller.onWillTerminate = { instance.beginShutdown() }
application.delegate = controller
instance.onReopen {
    _ = controller.applicationShouldHandleReopen(application, hasVisibleWindows: true)
}
// A regular app: it stays in the Dock and the app switcher, and a Dock click reopens the main window.
application.setActivationPolicy(.regular)
AppIcons.apply()
withExtendedLifetime(instance) { application.run() }
