import Darwin
import Foundation
import Testing

@testable import OpenHootDesktop

struct SkydiveShellTests {
    @Test func exactCommandIncludesBothStreamsAndStatus() async throws {
        let shell = SkydiveShell()
        let answer = try await shell.run(#"printf '%s\n' '中文 ; $HOME'; printf 'problem' >&2; exit 17"#)
        #expect(answer == "Exit code 17\n中文 ; $HOME\nproblem")
        let signal = try await shell.run("kill -TERM $$")
        #expect(signal == "Signal \(SIGTERM)\n")
        await #expect(throws: (any Error).self) { try await shell.run("exit 0\0ignored") }
    }

    @Test func temporaryHomeClosedStdinAndNoInheritedDescriptorsOrLoginEnvironment() async throws {
        var pair = [Int32](repeating: -1, count: 2)
        try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
        defer { for fd in pair { close(fd) } }
        let socket = fcntl(pair[0], F_DUPFD, 80)
        try #require(socket >= 0)
        defer { close(socket) }
        let result = try await SkydiveShell().run(
            """
            if read value; then exit 1; fi
            [ "$HOME" -ef . ] && [ "$TMPDIR" -ef . ] || exit 2
            [ ! -e /dev/fd/\(socket) ] || exit 3
            [ -z "${SSH_AUTH_SOCK+x}${OPENAI_API_KEY+x}${CODEX_HOME+x}${USER+x}" ] || exit 4
            touch sample && printf '%s' "$HOME"
            """)
        let lines = result.components(separatedBy: "\n")
        try #require(lines.count == 2 && lines.first == "Exit code 0")
        #expect(lines[1].contains("openhoot-shell-"))
        #expect(!FileManager.default.fileExists(atPath: lines[1]))
    }

    @Test func largeOutputIsDrainedEvenAfterTruncation() async throws {
        let result = try await SkydiveShell().run("yes X | head -c 262144 >&2; exit 9")
        #expect(result == "Exit code 9 (output truncated)\n" + String(repeating: "X\n", count: 8192))
    }

    @Test func deadlineStopsAnUnresponsiveCommand() async throws {
        let shell = SkydiveShell(timeout: .milliseconds(80))
        let result = try await shell.run("trap '' TERM; sleep 10")
        #expect(result.hasPrefix("Timed out"))
    }

    @Test func cancellationStopsTheShellAndItsChildWithoutWaitingForSleep() async throws {
        let marker = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: marker) }
        let path = marker.path.replacingOccurrences(of: "'", with: "'\\''")
        let task = Task { try await SkydiveShell().run("trap '' TERM; sleep 10 & echo $$ $! > '\(path)'; wait") }
        defer { task.cancel() }
        var pids = [pid_t]()
        let deadline = ContinuousClock.now + .milliseconds(400)
        while pids.count != 2, .now < deadline {
            try await Task.sleep(for: .milliseconds(5))
            let raw = try? String(contentsOf: marker, encoding: .utf8)
            pids = raw?.split(whereSeparator: \.isWhitespace).compactMap { pid_t($0) } ?? []
        }
        try #require(pids.count == 2 && pids.allSatisfy { $0 > 1 && kill($0, 0) == 0 })
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        let end = ContinuousClock.now + .milliseconds(400)
        while pids.contains(where: { kill($0, 0) == 0 }), .now < end {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(pids.allSatisfy { kill($0, 0) == -1 && errno == ESRCH })
    }
}
