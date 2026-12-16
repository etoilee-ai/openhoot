import Darwin
import Foundation
import OpenHootTelemetry
import XCTest

final class DevConsoleTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        // Keep the socket path within Darwin's 104-byte limit even with a long TMPDIR.
        home = URL(fileURLWithPath: "/tmp/openhoot-console-\(UUID().uuidString)")
        try FileManager.default.createDirectory(
            at: home, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: home)
    }

    private func connect() throws -> (DevConsole, FileHandle) {
        let path = home.appendingPathComponent("dev socket").path
        let listener = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listener >= 0 else { throw POSIXError(.EIO) }
        defer { close(listener) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bound == 0, listen(listener, 1) == 0 else { throw POSIXError(.EIO) }
        let console = try DevConsole(path: path)
        let peer = accept(listener, nil, nil)
        guard peer >= 0 else { throw POSIXError(.EIO) }
        return (console, FileHandle(fileDescriptor: peer, closeOnDealloc: true))
    }

    private func output(_ peer: FileHandle) -> String {
        var bytes = [UInt8](repeating: 0, count: 4096)
        var data = Data()
        while true {
            let count = recv(peer.fileDescriptor, &bytes, bytes.count, MSG_DONTWAIT)
            guard count > 0 else { break }
            data.append(contentsOf: bytes.prefix(count))
        }
        return String(decoding: data, as: UTF8.self)
    }

    func testOnlyCatalogMetricsAndRegisteredErrorsReachTerminal() throws {
        let (console, peer) = try connect()
        let log = RuntimeLog(
            home: home, process: .core, appSessionID: "session", runID: "run",
            mirror: false, devConsole: console, now: { Date(timeIntervalSince1970: 3661.125) })
        log.record(.coreStarted, ["pid": 42, "commit": "private", "recovered_captures": 1])
        log.record(
            .taskFailed, level: .warn, code: .executorOffline,
            context: LogContext(captureID: "capture", taskID: "task"),
            ["executor": "codex", "alertable": false, "exit_code": "secret", "elapsed_ms": 8, "unknown": 27])
        log.record(
            .resourceSampled, code: TelemetryCode(rawValue: "private\nrelaunch"),
            ["rss_mb": 42.125, "cpu_pct": .double(.nan), "audio_buffer_ms": -1])
        log.flush()
        try console.requestRelaunch()
        XCTAssertEqual(
            output(peer),
            """
            01:01:01.125Z [core] INFO core.started recovered_captures=1
            01:01:01.125Z [core] WARN task.failed code=executor.offline alertable=false elapsed_ms=8
            01:01:01.125Z [core] INFO resource.sampled rss_mb=42.1
            relaunch

            """)
    }

    func testDisconnectNotifiesAppAndDoesNotBreakLocalLogging() throws {
        let (console, peer) = try connect()
        let log = RuntimeLog(
            home: home, process: .app, appSessionID: nil, runID: nil, mirror: false, devConsole: console)
        let disconnected = expectation(description: "Launcher closed the socket")
        console.onDisconnect { disconnected.fulfill() }
        XCTAssertEqual(shutdown(peer.fileDescriptor, SHUT_WR), 0)
        wait(for: [disconnected], timeout: 0.5)
        log.record(.appStopped)
        log.flush()
        XCTAssertTrue(output(peer).hasSuffix(" [app] INFO app.stopped\n"))
        try peer.close()
        XCTAssertThrowsError(try console.requestRelaunch())
        log.record(.helperExited)
        log.flush()
        XCTAssertEqual(log.status["eventsWritten"] as? Int, 2)
        console.reportExit(.stopped)
        let exitFile = home.appendingPathComponent("dev socket.exit")
        XCTAssertEqual(try String(contentsOf: exitFile, encoding: .utf8), "stopped")
    }

    func testStartupResultIsIndependentOfLogsAndCannotBeOverwritten() throws {
        let (console, peer) = try connect()
        let exitFile = home.appendingPathComponent("dev socket.exit")
        console.reportExit(.startupFailed)
        console.reportExit(.stopped)
        XCTAssertEqual(try String(contentsOf: exitFile, encoding: .utf8), "startup-failed")
        XCTAssertEqual(output(peer), "")
    }

    func testRejectsInvalidSocketPaths() {
        for path in ["", "relative", "/tmp/invalid\0suffix"] {
            XCTAssertThrowsError(try DevConsole(path: path)) { XCTAssertEqual(($0 as? POSIXError)?.code, .EINVAL) }
        }
        XCTAssertThrowsError(try DevConsole(path: "/" + String(repeating: "界", count: 40))) {
            XCTAssertEqual(($0 as? POSIXError)?.code, .ENAMETOOLONG)
        }
    }
}
