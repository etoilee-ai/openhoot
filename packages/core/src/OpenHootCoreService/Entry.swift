import Darwin
import Foundation
import OpenHootApplication
import OpenHootComposition
import OpenHootConfiguration
import OpenHootConnectorExecution
import OpenHootContracts
import OpenHootExecution
import OpenHootTransport

@main
struct OpenHootCore {
    @MainActor
    static func main() async {
        if CommandLine.arguments.dropFirst().first == "--resume-desktop-cli" {
            DesktopCLIResume.run(Array(CommandLine.arguments.dropFirst(2)))
        }
        if CommandLine.arguments.dropFirst().first == "--run-agent" { runAgent() }
        guard CommandLine.arguments.count == 1 else { exit(64) }
        signal(SIGPIPE, SIG_IGN)
        let (signals, continuation) = AsyncStream<Int32>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        var sources: [DispatchSourceSignal] = []
        for number in [SIGTERM, SIGINT] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { continuation.yield(number) }
            source.resume()
            sources.append(source)
        }
        defer {
            for source in sources { source.cancel() }
            continuation.finish()
        }

        var engine: CoreEngine?
        var server: CoreServer?
        var parent: ParentControlChannel?
        var lease: RuntimeLease?
        defer { withExtendedLifetime(lease) {} }
        do {
            let config = try Configuration()
            // Claim storage before restoring tasks or opening SQLite, even on a different port.
            lease = try RuntimeLease(home: config.home, name: "core")
            if ProcessInfo.processInfo.environment["OPENHOOT_PARENT_PIPE"] == "1" {
                parent = try ParentControlChannel {
                    // The local capability belongs to this parent App. An orphan cannot be adopted
                    // by a replacement App, so revoke and use normal shutdown to release its port.
                    continuation.yield(SIGTERM)
                }
            }
            let assembly = try CoreAssembly.assemble(
                config: config, platform: .desktop, prewarmDictation: parent != nil, openHootTasksEnabled: parent != nil
            )
            let core = assembly.engine
            let connectors = assembly.connectors
            connectors.authorizeLocal(parent?.connectorBindings)
            parent?.onConnectorChange = { [weak connectors] in connectors?.authorizeLocal($0) }
            engine = core
            let transport = CoreServer(engine: core, port: config.port, localToken: parent?.localToken)
            server = transport
            try await transport.start()
            if parent != nil, let port = transport.listeningPort {
                try FileHandle.standardOutput.write(
                    contentsOf: JSONEncoder().encode(CoreReady(pid: getpid(), port: port))
                        + Data([10]))
            } else {
                print("OpenHootCore: http://127.0.0.1:\(config.port)/debug")
            }
            for await _ in signals { break }
        } catch {
            let message = "Native core could not start: \(error.localizedDescription)\n"
            try? FileHandle.standardError.write(contentsOf: Data(message.utf8))
            try? lease?.markStopping()
            await engine?.shutdown()
            await server?.stop()
            exit(1)
        }
        try? lease?.markStopping()
        await engine?.shutdown()
        await server?.stop()
        parent?.close()
    }

    /// Process launches this helper before exec so every descendant belongs to the cancellable group.
    private static func runAgent() -> Never {
        let arguments = Array(CommandLine.arguments.dropFirst(2))
        guard !arguments.isEmpty else { exit(64) }
        if getpgrp() != getpid(), setsid() < 0 { exit(70) }
        for number in [SIGTERM, SIGINT, SIGPIPE] { signal(number, SIG_DFL) }
        var argv = arguments.map { strdup($0) } + [nil]
        argv.withUnsafeMutableBufferPointer { buffer in
            _ = execvp(buffer[0]!, buffer.baseAddress!)
        }
        for argument in argv.compactMap({ $0 }) { free(argument) }
        try? FileHandle.standardError.write(
            contentsOf: Data("Cannot start agent executable\n".utf8))
        exit(127)
    }
}
