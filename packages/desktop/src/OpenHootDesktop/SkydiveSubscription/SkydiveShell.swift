import Darwin
import Foundation

/// One noninteractive command per tool call. The caller owns listening-session authorization.
struct SkydiveShell: Sendable {
    private enum Failure: Error { case invalidCommand, unavailable }
    private let timeout: Duration

    init(timeout: Duration = .seconds(15)) {
        self.timeout = timeout
    }

    func run(_ command: String) async throws -> String {
        try await Self.execute(command, timeout: timeout)
    }

    private static func execute(_ command: String, timeout: Duration) async throws -> String {
        try Task.checkCancellation()
        guard !command.utf8.contains(0), !command.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw Failure.invalidCommand
        }
        let home = FileManager.default.temporaryDirectory.appending(path: "openhoot-shell-\(UUID())")
        try FileManager.default.createDirectory(
            at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: home) }
        let pipe = Pipe()
        let fd = pipe.fileHandleForReading.fileDescriptor
        guard fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw Failure.unavailable }
        let pid = try launch(command, home: home.path, output: pipe.fileHandleForWriting.fileDescriptor)
        defer {
            // Keep the leader unreaped until the group signal to prevent PID reuse.
            kill(-pid, SIGKILL)
            while waitpid(pid, nil, 0) < 0 && errno == EINTR {}
            try? pipe.fileHandleForReading.close()
        }
        try pipe.fileHandleForWriting.close()
        let deadline = ContinuousClock.now + timeout
        var output = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        var truncated = false

        func drain() throws -> Bool {
            let count = read(fd, &buffer, buffer.count)
            guard count > 0 else {
                if count < 0, errno != EAGAIN, errno != EINTR { throw Failure.unavailable }
                return false
            }
            let kept = min(count, buffer.count - output.count)
            output.append(contentsOf: buffer.prefix(kept))
            truncated = truncated || kept < count
            return true
        }

        let status: String
        while true {
            try Task.checkCancellation()
            var info = siginfo_t()
            if waitid(P_PID, id_t(pid), &info, WEXITED | WNOHANG | WNOWAIT) < 0 {
                if errno == EINTR { continue }
                throw Failure.unavailable
            }
            if info.si_pid == pid {
                while !truncated, try drain() {}
                status = info.si_code == CLD_EXITED ? "Exit code \(info.si_status)" : "Signal \(info.si_status)"
                break
            }
            if ContinuousClock.now >= deadline {
                status = "Timed out. Process group stopped."
                break
            }
            if try !drain() { try await Task.sleep(for: .milliseconds(8)) }
        }
        return status + (truncated ? " (output truncated)" : "") + "\n" + String(decoding: output, as: UTF8.self)
    }

    private static func launch(_ command: String, home: String, output: Int32) throws -> pid_t {
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw Failure.unavailable }
        defer { posix_spawnattr_destroy(&attributes) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw Failure.unavailable }
        defer { posix_spawn_file_actions_destroy(&actions) }
        let flags = Int16(
            POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF)
        var mask = sigset_t()
        var signals = sigset_t()
        sigfillset(&signals)
        guard posix_spawnattr_setflags(&attributes, flags) == 0,
            posix_spawnattr_setpgroup(&attributes, 0) == 0,
            posix_spawnattr_setsigmask(&attributes, &mask) == 0,
            posix_spawnattr_setsigdefault(&attributes, &signals) == 0,
            posix_spawn_file_actions_addchdir_np(&actions, home) == 0,
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
            posix_spawn_file_actions_adddup2(&actions, output, STDOUT_FILENO) == 0,
            posix_spawn_file_actions_adddup2(&actions, output, STDERR_FILENO) == 0
        else { throw Failure.unavailable }
        let words = ["/bin/sh", "-c", command]
        let variables = ["HOME=\(home)", "TMPDIR=\(home)", "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL=en_US.UTF-8"]
        let arguments = words.map { strdup($0) } + [nil]
        let environment = variables.map { strdup($0) } + [nil]
        defer { for pointer in arguments + environment { free(pointer) } }
        var pid: pid_t = 0
        try Task.checkCancellation()
        guard posix_spawn(&pid, "/bin/sh", &actions, &attributes, arguments, environment) == 0 else {
            throw Failure.unavailable
        }
        return pid
    }
}
