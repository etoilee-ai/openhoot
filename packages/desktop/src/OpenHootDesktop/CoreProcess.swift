import Foundation
import OpenHootConfiguration
import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootInterface
import OpenHootTelemetry

/// Starts the core as a child process when nothing answers on its port, and stops it on quit.
/// Every build resolves the Swift helper relative to the App bundle.
@MainActor
package final class CoreProcess {
    private let runtime: CoreRuntime?
    private let port: Int
    private let environment: [String: String]
    private var home: URL { OpenHootEnvironment.home(environment: environment) }
    private var process: Process?
    package let localToken = UUID().uuidString + UUID().uuidString
    private var controlPipe: Pipe?
    private var outputPipe: Pipe?
    private var readyBuffer = Data()
    private var waitingForCoreSince: Date?
    private var portOccupant: (checkedAt: Date, description: String)?
    private var portOccupantLookup: Task<Void, Never>?
    private let describePortOccupant: @Sendable (Int) -> String
    package private(set) var listeningPort: Int?

    private var connectorBindings: ConnectorBindings?
    package func updateConnectors(_ binding: ConnectorBindings?) {
        guard connectorBindings != binding else { return }
        connectorBindings = binding
        sendControl(kind: "bindings")
    }

    private func sendControl(kind: String, localToken: String? = nil) {
        let frame = ParentControlFrame(kind: kind, localToken: localToken, connectors: connectorBindings)
        guard let pipe = controlPipe, let data = try? JSONEncoder().encode(frame) else { return }
        do { try pipe.fileHandleForWriting.write(contentsOf: data + Data([10])) } catch {
            try? pipe.fileHandleForWriting.close()
            controlPipe = nil
        }
    }
    private var lastLaunch = Date.distantPast
    /// Launches since the app last reached a core. One early exit is expected when a previous core was
    /// still giving up the port; only a second one is worth telling the user.
    private var launchesSinceAttached = 0
    private var failedConnectionAttempts = 0
    private let log: any RuntimeLogging
    /// Process-lifetime App session shared by helper restarts. The App passes the ID its own runtime log
    /// uses, so the local App and helper logs correlate on one value.
    private let appSessionID: String
    /// The specific child whose orderly shutdown the App requested.
    private var stoppingProcess: Process?
    /// Runs on the main actor after a helper this app started has exited.
    package var onExit: ((_ expected: Bool, _ status: Int, _ observedAt: Date) -> Void)?

    package init(
        port: Int, bundle: Bundle = .main,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        describePortOccupant: @escaping @Sendable (Int) -> String = { PortOccupant.describe(port: $0) },
        log: any RuntimeLogging = DisabledRuntimeLog(),
        appSessionID: String = UUID().uuidString.lowercased()
    ) {
        self.port = port
        self.environment = environment
        self.describePortOccupant = describePortOccupant
        self.log = log
        self.appSessionID = appSessionID
        runtime = CoreRuntime(
            bundle: bundle,
            environment: self.environment,
            homeDirectory: FileManager.default.homeDirectoryForCurrentUser
        )
    }

    /// Returns a user-readable reason when the core cannot be started, nil when it is running or was just started.
    package func launchIfNeeded() -> AppText? {
        if let process, process.isRunning {
            return listeningPort == nil && Date().timeIntervalSince(lastLaunch) > 15
                ? AppText("核心仍在启动，请稍候。", "The core is still starting. Please wait.") : nil
        }
        listeningPort = nil
        failedConnectionAttempts = 0
        do { try RuntimeLease.check(home: home, name: "core") } catch RuntimeLease.Failure.busy(
            let owner)
        {
            let pid = owner.map { String($0.pid) } ?? "?"
            if let owner, !owner.stopping, owner.isRunning,
                RuntimeLease.Owner.process(owner.parentPID) != nil
            {
                return AppText(
                    "另一核心（PID \(pid)）正在使用此数据目录。请退出所属应用，或使用独立的 OPENHOOT_HOME。",
                    "Another core (PID \(pid)) is using this data directory. Quit its app or use a separate OPENHOOT_HOME."
                )
            }
            if waitingForCoreSince == nil { waitingForCoreSince = Date() }
            if Date().timeIntervalSince(waitingForCoreSince!) < 15 { return nil }
            return AppText(
                "正在等待使用此数据目录的核心（PID \(pid)）退出。",
                "Waiting for the core using this data directory (PID \(pid)) to exit.")
        } catch {
            return AppText("无法检查核心的数据目录锁。", "Cannot check the core's data directory lock.")
        }
        waitingForCoreSince = nil
        // Something still holds the port: a core that is finishing its capture after the previous app
        // quit (it takes seconds), or one started by hand. A second core would exit with EADDRINUSE, so
        // report the conflict while the client retries /openhoot; start only once the port is free.
        if port != 0, portIsTaken() {
            refreshPortOccupant()
            let owner = portOccupant?.description ?? "another process"
            return AppText(
                "端口 \(port) 被\(owner)占用。请退出该程序，或配置独立的 OPENHOOT_PORT 和 OPENHOOT_HOME。",
                "Port \(port) is used by \(owner). Quit that process or configure separate OPENHOOT_PORT and OPENHOOT_HOME values."
            )
        }
        clearPortOccupant()
        guard let runtime else {
            return AppText(
                "这个构建没有记录核心的位置，请重新运行 build.sh",
                "This build has no core location. Run build.sh again.")
        }
        let executable = runtime.executablePath
        let runtimeDirectory = runtime.directory
        let files = FileManager.default
        guard files.isExecutableFile(atPath: executable) else {
            return AppText("找不到核心执行文件：\(executable)", "Core executable not found: \(executable)")
        }
        // A core that exits at once (port taken, invalid settings) must not be restarted in a tight loop.
        guard Date().timeIntervalSince(lastLaunch) > 3 else {
            return launchesSinceAttached >= 2
                ? AppText("核心启动后退出了，正在重试", "The core exited after starting. Retrying.") : nil
        }
        lastLaunch = Date()
        launchesSinceAttached += 1

        let child = Process()
        child.executableURL = URL(fileURLWithPath: executable)
        child.currentDirectoryURL = URL(fileURLWithPath: runtimeDirectory)
        child.arguments = []
        child.environment = helperEnvironment()
        let log = logHandle()
        try? controlPipe?.fileHandleForWriting.close()
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        readyBuffer = Data()
        let output = Pipe()
        child.standardOutput = output
        child.standardError = log
        let pipe = Pipe()
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        child.standardInput = pipe
        let launchedAt = Date()
        child.terminationHandler = { [weak self] process in
            let observedAt = Date()
            let status = Int(process.terminationStatus)
            let signaled = process.terminationReason == .uncaughtSignal
            Task { @MainActor in
                guard let self else { return }
                let expected = self.stoppingProcess === process
                self.onExit?(expected, status, observedAt)
                guard !expected else { return }
                self.exited(
                    pid: process.processIdentifier, status: status, signaled: signaled,
                    since: launchedAt, expected: false)
            }
        }
        do {
            try child.run()
        } catch {
            return AppText(
                "核心启动失败：\(error.localizedDescription)",
                "Core failed to start: \(error.localizedDescription)")
        }
        process = child
        outputPipe = output
        try? output.fileHandleForWriting.close()
        let pid = child.processIdentifier
        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            try? log.write(contentsOf: data)
            Task { @MainActor in self?.receivedReadiness(data, pid: pid) }
        }
        try? pipe.fileHandleForReading.close()
        controlPipe = pipe
        sendControl(kind: "bootstrap", localToken: localToken)
        self.log.record(
            .helperSpawned,
            ["pid": .int(Int(child.processIdentifier)), "launch_count": .int(launchesSinceAttached)])
        return nil
    }

    /// The App's environment plus the values only this App decides, never ones inherited from it.
    func helperEnvironment() -> [String: String] {
        var environment = self.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        environment["OPENHOOT_PORT"] = String(port)
        environment["OPENHOOT_PARENT_PIPE"] = "1"
        environment["OPENHOOT_APP_SESSION_ID"] = appSessionID
        return environment
    }

    private func exited(pid: Int32, status: Int, signaled: Bool, since: Date, expected: Bool) {
        log.record(
            .helperExited, level: expected ? .info : .warn,
            [
                "pid": .int(Int(pid)), "reason": signaled ? "uncaught_signal" : "exit",
                "status": .int(status), "uptime_ms": .int(Int(Date().timeIntervalSince(since) * 1000)),
                "expected": .bool(expected),
            ])
    }

    /// Readiness suppresses startup noise, but a ready child can still become unreachable.
    package func connectionProblem() -> AppText? {
        if let problem = launchIfNeeded() { return problem }
        guard listeningPort != nil else { return nil }
        failedConnectionAttempts += 1
        return failedConnectionAttempts >= 5
            ? AppText("连不上核心，正在重试", "Cannot reach the core. Retrying.") : nil
    }

    private func refreshPortOccupant() {
        guard portOccupantLookup == nil,
            portOccupant == nil || Date().timeIntervalSince(portOccupant!.checkedAt) > 5
        else { return }
        portOccupantLookup = Task { [weak self, describePortOccupant, port] in
            let description = await Task.detached(priority: .utility) {
                describePortOccupant(port)
            }.value
            guard !Task.isCancelled, let self else { return }
            self.portOccupant = (Date(), description)
            self.portOccupantLookup = nil
        }
    }

    private func clearPortOccupant() {
        portOccupantLookup?.cancel()
        portOccupantLookup = nil
        portOccupant = nil
    }

    private func receivedReadiness(_ data: Data, pid: Int32) {
        guard process?.processIdentifier == pid, process?.isRunning == true, listeningPort == nil
        else { return }
        readyBuffer.append(data)
        guard readyBuffer.count <= 4096 else {
            readyBuffer.removeAll()
            return
        }
        guard let newline = readyBuffer.firstIndex(of: 10),
            let ready = try? JSONDecoder().decode(CoreReady.self, from: readyBuffer[..<newline]),
            ready.kind == "ready", ready.pid == pid, (1...65535).contains(ready.port),
            port == 0 || port == ready.port
        else { return }
        listeningPort = ready.port
        failedConnectionAttempts = 0
        readyBuffer.removeAll()
    }

    package func attached() {
        launchesSinceAttached = 0
        failedConnectionAttempts = 0
    }

    /// Asks the core to stop and waits for it to exit, so that the port is free when this returns. A core
    /// that needs longer is left to finish by itself: killing it would orphan the agents it is stopping.
    package func stop(waitingUpTo seconds: TimeInterval) {
        clearPortOccupant()
        // Closing the parent pipe alone can make the helper exit before terminate() is called.
        if let process, process.isRunning { stoppingProcess = process }
        try? controlPipe?.fileHandleForWriting.close()
        controlPipe = nil
        guard let process, process.isRunning else { return }
        process.terminate()
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < deadline { usleep(50_000) }
        outputPipe?.fileHandleForReading.readabilityHandler = nil
        listeningPort = nil
        if !process.isRunning {
            exited(
                pid: process.processIdentifier, status: Int(process.terminationStatus),
                signaled: process.terminationReason == .uncaughtSignal, since: lastLaunch,
                expected: true)
        }
    }

    private func portIsTaken() -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        return withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
    }

    private func logHandle() -> FileHandle {
        let directory = home.appendingPathComponent("runs")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(
            of: ":", with: "")
        let file = directory.appendingPathComponent("core-from-app-\(stamp).log")
        FileManager.default.createFile(atPath: file.path, contents: nil)
        return (try? FileHandle(forWritingTo: file)) ?? .nullDevice
    }
}
