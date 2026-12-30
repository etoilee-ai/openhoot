import Foundation
import LightweightCodeRequirements
import OpenHootPorts
import OpenHootSupport

/// Owns a process group so cancellation and shutdown include tools started by an agent.
@MainActor
package final class AgentProcess {
    private let process = Process()
    private let input = Pipe()
    private var reader: Task<Void, Never>?
    /// The reader reached the end of the output (or failed), so closing it loses nothing.
    private var readerFinished = false
    private var timeout: Task<Void, Never>?
    private var exitWaiters: [CheckedContinuation<Int32, Never>] = []
    private var exitCode: Int32?
    private var exitedBySignal = false
    /// OpenHoot asked the process to stop (time limit, result received, cancel).
    private var stopRequested = false
    private var groupCleanup: Task<Void, Never>?
    private var outputChannel: DispatchIO?
    private var writer: Task<Void, Error>?
    private let wrapper: URL
    package var onLine: (String) -> Void = { _ in }
    package var onSend: ([String: Any]) -> Void = { _ in }
    package var onExit: () -> Void = {}
    /// Optional total stdout budget for a single, bounded exchange, including unterminated lines.
    var maximumOutputBytes: Int?
    /// True once the time limit stopped the process.
    package private(set) var timedOut = false
    package var running: Bool { process.isRunning }
    package var started: Bool { process.processIdentifier > 0 }
    /// How the process ended: its exit status, or the signal that ended it unless OpenHoot had asked
    /// it to stop. Nil while it runs.
    package var ownExit: ProcessExit? {
        guard let exitCode else { return nil }
        guard exitedBySignal else { return ProcessExit(code: Int(exitCode)) }
        return stopRequested ? nil : ProcessExit(signal: Int(exitCode))
    }
    package init(wrapper: URL = URL(fileURLWithPath: CommandLine.arguments[0])) {
        self.wrapper = wrapper
    }

    /// `mergeErrors` delivers stderr lines with stdout, for helper commands whose errors explain a failure.
    /// A nil `seconds` sets no time limit; the process runs until it exits or is stopped.
    package func start(
        _ command: [String], launch: ExecutorLaunch? = nil, cwd: URL, environment: [String: String], seconds: Double?,
        mergeErrors: Bool = false
    )
        throws
    {
        let output = Pipe()
        if let launch, let signature = launch.verification?.signature {
            // The requirement must apply to the CLI itself, never a shell or the helper wrapper.
            // Foundation starts it in a new process group, so stopGroup also covers its tools.
            guard command.first == launch.executable, launch.isCurrent else {
                throw CoreFailure("The desktop CLI changed before launch")
            }
            let url = URL(fileURLWithPath: launch.executable)
            process.executableURL = url
            process.arguments = Array(command.dropFirst())
            process.launchRequirement = signature.requirement
        } else {
            process.executableURL = wrapper
            process.arguments = ["--run-agent"] + command
        }
        process.currentDirectoryURL = cwd
        process.environment = environment
        process.standardInput = input
        process.standardOutput = output
        process.standardError = mergeErrors ? output : FileHandle.nullDevice
        process.terminationHandler = { [weak self] child in
            let status = child.terminationStatus
            let signaled = child.terminationReason == .uncaughtSignal
            Task { @MainActor in
                guard let self else { return }
                self.exitCode = status
                self.exitedBySignal = signaled
                self.timeout?.cancel()
                self.stopGroup()
                self.onExit()
                for waiter in self.exitWaiters { waiter.resume(returning: status) }
                self.exitWaiters = []
            }
        }
        try process.run()
        readOutput(output.fileHandleForReading)
        guard let seconds else { return }
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.timedOut = true
            self?.stop()
        }
    }

    /// Each pipe needs independently scheduled reads. FileHandle.bytes can block other pipes
    /// while a warm app-server is silent, even after a different child wrote its reply and exited.
    private func readOutput(_ handle: FileHandle) {
        let queue = DispatchQueue(label: "ai.adastralab.openhoot.agent-output")
        let channel = DispatchIO(type: .stream, fileDescriptor: handle.fileDescriptor, queue: queue) { @Sendable _ in
            try? handle.close()
        }
        outputChannel = channel
        channel.setLimit(lowWater: 1)
        let (chunks, input) = AsyncThrowingStream<Data, Error>.makeStream()
        let limit = maximumOutputBytes ?? Int.max
        channel.read(offset: 0, length: limit, queue: queue) { @Sendable done, bytes, error in
            if let bytes, !bytes.isEmpty { input.yield(Data(bytes)) }
            if error != 0 {
                input.finish(throwing: POSIXError(.init(rawValue: error) ?? .EIO))
            } else if done {
                input.finish()
            }
        }
        reader = Task { [weak self] in
            var line = Data()
            var remaining = limit
            do {
                for try await chunk in chunks {
                    remaining -= chunk.count
                    guard remaining > 0 else {
                        self?.stop()
                        break
                    }
                    var rest = chunk[...]
                    while let end = rest.firstIndex(where: { $0 == 10 || $0 == 13 }) {
                        line.append(rest[..<end])
                        if !line.isEmpty {
                            self?.onLine(String(decoding: line, as: UTF8.self))
                            line.removeAll(keepingCapacity: true)
                        }
                        rest = rest[(end + 1)...]
                    }
                    line.append(rest)
                }
                if !line.isEmpty { self?.onLine(String(decoding: line, as: UTF8.self)) }
            } catch { self?.stop() }
            self?.readerFinished = true
        }
    }
    /// Ends the child's stdin, for commands that must not wait for input.
    package func closeInput() {
        try? input.fileHandleForWriting.close()
    }
    /// Runs a helper command without input and collects stdout and stderr together; `each` sees
    /// every line as it arrives.
    package func runToEnd(
        _ command: [String], launch: ExecutorLaunch? = nil, cwd: URL, environment: [String: String], seconds: Double?,
        each: @escaping (String) -> Void = { _ in }
    ) async throws -> BoundedCommand.Outcome {
        var lines: [String] = []
        onLine = {
            lines.append($0)
            each($0)
        }
        try start(command, launch: launch, cwd: cwd, environment: environment, seconds: seconds, mergeErrors: true)
        closeInput()
        let status = await wait()
        return .init(status: status, output: lines.joined(separator: "\n"), timedOut: timedOut)
    }
    package func send(_ object: [String: Any], trace: Bool = true) async throws {
        guard running else { throw CoreFailure("Agent process is not running") }
        let data = try jsonData(object) + Data([10])
        if trace { onSend(object) }
        try await write(data)
    }
    /// One line of plain text on stdin, such as a code a login prompts for.
    package func send(line: String) async throws {
        try await write(Data((line + "\n").utf8))
    }
    private func write(_ data: Data) async throws {
        guard running else { throw CoreFailure("Agent process is not running") }
        let previous = writer
        let handle = input.fileHandleForWriting
        let write = Task.detached {
            try await previous?.value
            try Task.checkCancellation()
            try handle.write(contentsOf: data)
        }
        writer = write
        try await write.value
    }
    package func wait() async -> Int32 {
        let code: Int32
        if let exitCode {
            code = exitCode
        } else {
            code = await withCheckedContinuation { exitWaiters.append($0) }
        }
        await reader?.value
        await groupCleanup?.value
        onLine = { _ in }
        onSend = { _ in }
        onExit = {}
        try? input.fileHandleForWriting.close()
        outputChannel?.close()
        return code
    }
    package func stop() {
        guard process.processIdentifier > 0 else { return }
        stopRequested = true
        stopGroup()
        if process.isRunning { process.terminate() }
    }
    private func stopGroup() {
        guard groupCleanup == nil else { return }
        let pid = process.processIdentifier
        // The wrapper owns this group even after its leader exits; children may still hold stdout.
        kill(-pid, SIGTERM)
        groupCleanup = Task { [weak self] in
            guard let self else { return }
            var groupExited = false
            for _ in 0..<20 {
                if kill(-pid, 0) != 0 {
                    groupExited = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            if !groupExited {
                kill(-pid, SIGKILL)
                if self.process.isRunning { kill(pid, SIGKILL) }
            }
            // Output written before the exit is still buffered in the pipe: let the reader take it
            // before closing. Close anyway when something outside the group keeps the pipe open.
            for _ in 0..<40 where !self.readerFinished {
                try? await Task.sleep(for: .milliseconds(25))
            }
            self.outputChannel?.close(flags: .stop)
        }
    }
}
