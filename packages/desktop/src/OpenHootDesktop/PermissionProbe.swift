import CoreGraphics
import Darwin
import Foundation

/// A stale signing identity can leave the switch on while macOS refuses the running App.
/// Only an explicit repair may clear that decision, scoped to this bundle ID and service.
package enum ScreenRecordingRepair {
    package enum Failure: Error { case unavailable, resetFailed }
    enum Result { case granted, reopen, request }

    /// Only a confirmed repair may show the native screen recording prompt. The prompt itself
    /// offers to open System Settings, so the caller only needs to refresh the grant afterward.
    static func perform(newLaunch: () -> Bool?) throws -> Result {
        let decision = try prepare(current: { CGPreflightScreenCaptureAccess() }, newLaunch: newLaunch, reset: reset)
        if decision == .request { _ = CGRequestScreenCaptureAccess() }
        return decision
    }

    static func arguments(for bundleID: String?) throws -> [String] {
        guard let bundleID, bundleID == "ai.adastralab.openhoot.dev" || bundleID == "ai.adastralab.openhoot" else {
            throw Failure.unavailable
        }
        return ["reset", "ScreenCapture", bundleID]
    }

    static func prepare(
        current: () -> Bool, newLaunch: () -> Bool?, reset: () throws -> Void
    ) throws -> Result {
        if current() { return .granted }
        guard let granted = newLaunch() else { throw Failure.unavailable }
        if granted { return .reopen }
        if current() { return .granted }
        try reset()
        return .request
    }

    private static func reset() throws {
        guard Bundle.main.bundleURL.pathExtension == "app" else { throw Failure.unavailable }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
        process.arguments = try arguments(for: Bundle.main.bundleIdentifier)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationReason == .exit, process.terminationStatus == 0 else { throw Failure.resetFailed }
    }
}

/// Asks a new launch of this App whether it has screen recording (owner 2026-12-04). macOS gives a
/// screen recording grant only to processes that start after it, so the running App keeps reading
/// it as off until it reopens. Launched with `argument`, the App answers through its exit status
/// before any of it starts (`main.swift`).
package enum PermissionProbe {
    package enum DiskAccess: Sendable {
        case granted, denied, unknown
    }

    /// macOS does not expose the Full Disk Access switch. Check effective access from this
    /// process by opening a system-protected file. Never read its contents or query the database.
    package static func fullDiskAccess() -> DiskAccess {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return .unknown }
        let descriptor = open("/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return diskAccessFailure(errno) }
        close(descriptor)
        return .granted
    }

    static func diskAccessFailure(_ error: Int32) -> DiskAccess {
        switch error {
        case EPERM, EACCES: .denied
        default: .unknown
        }
    }

    package static let argument = "--check-screen-recording"
    static let granted: Int32 = 40
    static let notGranted: Int32 = 41

    /// First thing in `main`: answers a probe and exits.
    package static func answerIfAsked(_ arguments: [String] = CommandLine.arguments) {
        guard arguments.dropFirst().contains(argument) else { return }
        exit(CGPreflightScreenCaptureAccess() ? granted : notGranted)
    }

    /// What a probe's exit status says; nil when it did not answer.
    static func answer(exitStatus: Int32) -> Bool? {
        switch exitStatus {
        case granted: true
        case notGranted: false
        default: nil
        }
    }

    /// Whether a new launch of this App has screen recording; nil when it could not tell. Blocks
    /// for at most `timeout`, so call it off the main thread.
    package static func screenRecordingInNewLaunch(timeout: Duration = .seconds(5)) -> Bool? {
        // Test hosts and `swift run` are not the App whose grant is asked about.
        guard Bundle.main.bundleURL.pathExtension == "app",
            let executable = Bundle.main.executableURL?.path
        else { return nil }
        var attributes: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        disclaim(&attributes)
        var actions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        // Typed out: CI's compiler otherwise reads the literal as C pointers, not strings.
        let words: [String] = [executable, argument]
        let arguments: [UnsafeMutablePointer<CChar>?] = words.map { strdup($0) } + [nil]
        let environment: [UnsafeMutablePointer<CChar>?] =
            ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { for pointer in arguments + environment { free(pointer) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, executable, &actions, &attributes, arguments, environment) == 0
        else { return nil }
        let deadline = ContinuousClock.now + timeout
        var status: Int32 = 0
        while waitpid(pid, &status, WNOHANG) == 0 {
            guard ContinuousClock.now < deadline else {
                kill(pid, SIGKILL)
                waitpid(pid, &status, 0)
                return nil
            }
            usleep(20_000)
        }
        // Exited normally (no signal): the exit status is the second byte.
        guard status & 0x7f == 0 else { return nil }
        return answer(exitStatus: (status >> 8) & 0xff)
    }

    /// The probe answers for itself rather than as part of this App, so macOS checks the grant as
    /// for a new launch instead of reusing what it decided for this process. libSystem SPI that
    /// Chromium and LLDB use; without it the probe still runs, as this App's child.
    private static func disclaim(_ attributes: inout posix_spawnattr_t?) {
        typealias Disclaim =
            @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        guard
            let symbol = dlsym(
                UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim")
        else { return }
        _ = unsafeBitCast(symbol, to: Disclaim.self)(&attributes, 1)
    }
}
