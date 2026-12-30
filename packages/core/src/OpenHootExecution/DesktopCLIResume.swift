import Darwin
import Foundation
import LightweightCodeRequirements
import OpenHootSupport

/// Terminal and Claude's pseudo-terminal start this helper after discovery. Apply the launch
/// requirement to the executable that will actually receive the session, even after an update.
package enum DesktopCLIResume {
    static func command(helper: String, publisher: DesktopCLIPublisher, executable: String, arguments: [String])
        -> [String]
    {
        [helper, "--resume-desktop-cli", publisher.rawValue, executable] + arguments
    }

    package static func run(_ arguments: [String]) -> Never {
        guard arguments.count >= 4, let publisher = DesktopCLIPublisher(rawValue: arguments[0]),
            arguments[1].hasPrefix("/"), let session = arguments.last, !session.isEmpty, !session.hasPrefix("-")
        else { exit(64) }
        let options = Array(arguments.dropFirst(2).dropLast())
        switch publisher {
        case .codex:
            guard options == ["resume"] else { exit(64) }
        case .claude:
            guard options == ["--resume"] || options == ["--desktop", "--resume"] else { exit(64) }
        }

        // During verification there is no child to forward to. A cancellation must terminate
        // this helper immediately, before it can launch a session.
        let cancellationSignals = [SIGTERM, SIGINT, SIGHUP, SIGQUIT]
        for number in cancellationSignals { signal(number, SIG_DFL) }
        let url = URL(fileURLWithPath: arguments[1])
        guard let requirement = try? publisher.launchRequirement(for: url) else {
            try? FileHandle.standardError.write(contentsOf: Data("Cannot verify signed desktop CLI\n".utf8))
            exit(127)
        }
        let child = Process()
        child.launchRequirement = requirement
        child.executableURL = url
        child.arguments = options + [session]
        // Terminal may have loaded fresh credentials since the task was created.
        child.environment = AgentRunner.environment(ProcessInfo.processInfo.environment)
        let group = getpgrp()
        let terminal = tcgetpgrp(STDIN_FILENO) >= 0

        // Source activation is asynchronous. Keep the default dispositions until every signal
        // has a registered listener, so cancellation during registration still prevents launch.
        let queue = DispatchQueue(label: "openhoot.resume.signals")
        let registered = DispatchGroup()
        let signals = cancellationSignals.map { number in
            let source = DispatchSource.makeSignalSource(signal: number, queue: queue)
            registered.enter()
            source.setRegistrationHandler { registered.leave() }
            source.setEventHandler {
                guard child.isRunning else { return }
                kill(-child.processIdentifier, number)
                // A stopped CLI cannot handle a pending termination signal until continued.
                kill(-child.processIdentifier, SIGCONT)
            }
            source.activate()
            return source
        }
        registered.wait()
        // Process creates a new process group. Defer forwarding until it owns the terminal.
        queue.suspend()
        for number in cancellationSignals { signal(number, SIG_IGN) }
        do {
            try child.run()
        } catch {
            try? FileHandle.standardError.write(contentsOf: Data("Cannot start signed desktop CLI\n".utf8))
            exit(127)
        }

        let pid = child.processIdentifier
        if terminal {
            signal(SIGTTOU, SIG_IGN)
            if tcgetpgrp(STDIN_FILENO) == group { continueJob(pid, group: group) }
        }
        queue.resume()
        // The shell tracks this helper while the CLI reads from its own process group. Claude's
        // --desktop pseudo-terminal has no shell to receive a stopped job.
        if terminal, !options.contains("--desktop"), getsid(0) != group {
            followStops(of: pid, group: group)
        }
        child.waitUntilExit()
        for source in signals { source.cancel() }
        if terminal, tcgetpgrp(STDIN_FILENO) == pid { tcsetpgrp(STDIN_FILENO, group) }
        exit(child.terminationReason == .exit ? child.terminationStatus : 128 + child.terminationStatus)
    }

    /// Block until a stop or exit. Foundation must still reap the child and collect its exit status.
    private static func followStops(of pid: pid_t, group: pid_t) {
        while true {
            var info = siginfo_t()
            let result = waitid(P_PID, id_t(pid), &info, WSTOPPED | WEXITED | WNOWAIT)
            if result == -1, errno == EINTR { continue }
            guard result == 0, info.si_code == CLD_STOPPED else { return }
            let owner = tcgetpgrp(STDIN_FILENO)
            guard owner >= 0 else {
                kill(-pid, SIGHUP)
                kill(-pid, SIGCONT)
                return
            }
            if owner == pid { tcsetpgrp(STDIN_FILENO, group) }
            // A background job can already have been brought forward while its CLI was reading.
            if owner != group { raise(SIGSTOP) }
            // fg returns the terminal to us. With bg the shell keeps it until the next fg.
            continueJob(pid, group: group)
        }
    }

    private static func continueJob(_ pid: pid_t, group: pid_t) {
        if tcgetpgrp(STDIN_FILENO) == group, tcsetpgrp(STDIN_FILENO, pid) != 0 {
            kill(-pid, SIGKILL)
            return
        }
        // A read before the terminal changes hands can stop the CLI with SIGTTIN.
        kill(-pid, SIGCONT)
    }
}
