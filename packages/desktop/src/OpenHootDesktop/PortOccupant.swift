import Foundation

/// Read-only diagnosis. Never terminate a process merely because it owns a port.
package enum PortOccupant {
    package static func describe(port: Int) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fpc"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return "another process" }
        let deadline = Date().addingTimeInterval(0.5)
        while process.isRunning, Date() < deadline { usleep(10_000) }
        guard !process.isRunning else {
            process.terminate()
            return "another process"
        }
        let text = String(
            decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let lines = text.split(separator: "\n")
        guard let pid = lines.first(where: { $0.hasPrefix("p") }).flatMap({ Int32($0.dropFirst()) })
        else { return "another process" }
        let command =
            lines.first(where: { $0.hasPrefix("c") }).map { String($0.dropFirst()) } ?? "process"
        return "\(command) (PID \(pid))"
    }
}
