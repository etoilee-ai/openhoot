import Darwin
import Foundation
import Synchronization

/// Each process connects to the development launcher independently. Only the app watches for its exit.
package final class DevConsole: Sendable {
    private let connection: FileHandle
    private let exitFile: URL
    private let partialLine = Mutex(false)

    package init(path: String) throws {
        var address = sockaddr_un()
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw POSIXError(.EINVAL) }
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        exitFile = URL(fileURLWithPath: path + ".exit")
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }

        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Self.socketError() }
        connection = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else {
            throw Self.socketError()
        }
        let size = socklen_t(address.sun_len)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, size) }
        }
        guard result == 0 else { throw Self.socketError() }
    }

    /// The launcher sends no data. Either input or EOF ends the session.
    package func onDisconnect(_ action: @escaping @Sendable () -> Void) {
        connection.readabilityHandler = { handle in
            handle.readabilityHandler = nil
            action()
        }
    }

    package func requestRelaunch() throws {
        try write("relaunch")
    }

    package enum Exit: String {
        case stopped, duplicate
        case startupFailed = "startup-failed"
    }

    /// The app writes once in the launcher's private directory. A full log socket cannot
    /// drop this result. The launcher treats a missing or incomplete result as a failure.
    package func reportExit(_ result: Exit) {
        try? Data(result.rawValue.utf8).write(to: exitFile, options: .withoutOverwriting)
    }

    func record(
        timestamp: String, process: LogProcess, event: LogEvent, level: LogLevel, code: TelemetryCode?,
        attributes: [String: LogValue]
    ) {
        var line = "\(timestamp.suffix(13)) [\(process.rawValue)] \(level.rawValue.uppercased()) \(event.name)"
        if let code, TelemetryCode.registered.contains(code) { line += " code=\(code.rawValue)" }
        for key in attributes.keys.sorted() where key != "pid" {
            guard let type = event.attributes[key], type == .int || type == .number || type == .bool else { continue }
            let value = TelemetryCatalog.value(type, attributes[key])
            guard value is Int || value is Bool || (value as? Double)?.isFinite == true else { continue }
            line += " \(key)=\(value)"
        }
        try? write(line)
    }

    /// Serialize log and control writes. If a slow reader accepts only a prefix, mark that line
    /// incomplete before writing again, even if the prefix was exactly "relaunch" without its newline.
    private func write(_ line: String) throws {
        try partialLine.withLock { partial in
            let bytes = Data(((partial ? "...\n" : "") + line + "\n").utf8)
            let count = bytes.withUnsafeBytes {
                send(connection.fileDescriptor, $0.baseAddress, $0.count, MSG_DONTWAIT)
            }
            guard count >= 0 else { throw Self.socketError() }
            partial = count < bytes.count
            if partial { throw POSIXError(.EAGAIN) }
        }
    }

    private static func socketError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
