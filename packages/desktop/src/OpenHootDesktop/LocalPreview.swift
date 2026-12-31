import Darwin
import Foundation
import OpenHootContracts

/// A locally built Preview can accept a restart request from its launcher. No listener, application
/// data or command line is shared. Release builds and ordinary Finder launches never opt in.
package struct LocalPreview {
    package let directory: URL
    private let pid = Data(String(getpid()).utf8)
    private var ready = false
    private var idleSamples = 0

    package init?(
        path: String?, bundleID: String? = Bundle.main.bundleIdentifier,
        environment: BuildEnvironment? = DesktopRuntime.info?.build?.buildEnvironment,
        releaseChannel: ReleaseChannel? = DesktopRuntime.info?.build?.releaseChannel
    ) {
        guard bundleID == DesktopLaunch.previewBundleID, environment == .preview, releaseChannel == nil,
            let path, path.hasPrefix("/")
        else { return nil }
        directory = URL(fileURLWithPath: path, isDirectory: true)
        var info = stat()
        guard lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
            info.st_uid == getuid(), info.st_mode & 0o777 == 0o700
        else { return nil }
    }

    /// Publish readiness only after a helper snapshot. Require two consecutive idle observations,
    /// and issue at most one quit per request if AppKit lets the user cancel a pending save.
    package mutating func shouldRestart(connected: Bool, idle: @autoclosure () -> Bool) -> Bool {
        if connected && !ready {
            do {
                try pid.write(to: directory.appendingPathComponent("ready"), options: .atomic)
                ready = true
            } catch {
                return false
            }
        }
        guard requested else {
            idleSamples = 0
            return false
        }
        guard idleSamples < 2 else { return false }
        idleSamples = connected && idle() ? idleSamples + 1 : 0
        return idleSamples == 2
    }

    /// The launcher refreshes the request while waiting. An abandoned build must never interrupt
    /// this session later, even if the Mac slept or a process ID was reused.
    private var requested: Bool {
        let path = directory.appendingPathComponent("restart").path
        let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
            info.st_nlink == 1, info.st_size == pid.count,
            (0...30).contains(time(nil) - info.st_mtimespec.tv_sec)
        else { return false }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        return (try? file.read(upToCount: pid.count)) == pid
    }
}
