import Darwin
import Foundation
import OpenHootTestSupport

/// Real helpers, private homes and no credentials: exercise kernel locks and listener assignment.
func testRuntimeOwnership() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appendingPathComponent("openhoot-ownership-\(UUID())")
    try files.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    var children: [Process] = []
    var controls: [Pipe] = []
    defer {
        for control in controls { try? control.fileHandleForWriting.close() }
        for child in children where child.isRunning {
            child.terminate()
            if (try? waitUntil("ownership cleanup", seconds: 8, { !child.isRunning })) == nil {
                kill(child.processIdentifier, SIGKILL)
            }
            child.waitUntilExit()
        }
    }
    func launch(_ home: String) throws -> (Process, Pipe) {
        let child = Process()
        let input = Pipe()
        let output = Pipe()
        child.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
        child.environment = [
            "OPENHOOT_HOME": root.appendingPathComponent(home).path, "OPENHOOT_PORT": "0",
            "OPENHOOT_PARENT_PIPE": "1", "PATH": "/usr/bin:/bin",
        ]
        child.standardInput = input
        child.standardOutput = output
        child.standardError = FileHandle.nullDevice
        // Bootstrap is tiny and can be queued before launch, even when a duplicate exits immediately.
        try input.fileHandleForWriting.write(
            contentsOf: Data("{\"kind\":\"bootstrap\",\"localToken\":\"\(UUID())\"}\n".utf8))
        try child.run()
        children.append(child)
        controls.append(input)
        try input.fileHandleForReading.close()
        try output.fileHandleForWriting.close()
        return (child, output)
    }
    func ready(_ child: Process, _ output: Pipe) throws -> Int {
        let fd = output.fileHandleForReading.fileDescriptor
        _ = fcntl(fd, F_SETFL, O_NONBLOCK)
        var data = Data()
        try waitUntil("helper ready frame", seconds: 10) {
            try require(child.isRunning, "helper exited before ready")
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = read(fd, &buffer, buffer.count)
            if count > 0 { data.append(contentsOf: buffer.prefix(count)) }
            return data.contains(10)
        }
        let frame = try object(data.prefix { $0 != 10 })
        try require(frame["kind"] as? String == "ready", "ready frame kind")
        try require(frame["pid"] as? Int32 == child.processIdentifier, "ready frame owner")
        guard let port = frame["port"] as? Int, (1...65535).contains(port) else {
            throw TestFailure("Invalid assigned port")
        }
        try require(try http(port).0 == 200, "ready is published after listening")
        return port
    }
    let (first, firstOutput) = try launch("one")
    let firstPort = try ready(first, firstOutput)
    let (isolated, isolatedOutput) = try launch("two")
    let isolatedPort = try ready(isolated, isolatedOutput)
    try require(firstPort != isolatedPort, "isolated cores must receive different ports")
    let (duplicate, _) = try launch("one")
    try waitUntil("same-home refusal", seconds: 5) { !duplicate.isRunning }
    duplicate.waitUntilExit()
    try require(duplicate.terminationStatus == 1, "same-home second core must fail")
    try require(try http(firstPort).0 == 200, "duplicate must not disturb existing core")
    kill(first.processIdentifier, SIGKILL)
    first.waitUntilExit()
    let (replacement, replacementOutput) = try launch("one")
    _ = try ready(replacement, replacementOutput)
    try require(isolated.isRunning, "recovery must not terminate another home")
    print("PASS allocated ports, exclusive home ownership, crash release and isolated recovery")
}
