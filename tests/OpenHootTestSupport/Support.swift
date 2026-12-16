import Darwin
import Foundation

package struct TestFailure: Error, CustomStringConvertible {
    package let description: String
    package init(_ description: String) { self.description = description }
}
package func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
    if try !condition() { throw TestFailure(message) }
}
package func waitUntil(_ message: String, seconds: Double = 5, _ predicate: () throws -> Bool)
    throws
{
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline {
        if try predicate() { return }
        Thread.sleep(forTimeInterval: 0.01)
    }
    throw TestFailure("Timed out: \(message)")
}
package func unusedPort() throws -> Int {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    try require(fd >= 0, "create socket")
    defer { close(fd) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    return try withUnsafeMutablePointer(to: &address) { pointer in
        try pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
            try require(
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0, "bind ephemeral port")
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            try require(getsockname(fd, $0, &size) == 0, "read ephemeral port")
            return Int(pointer.pointee.sin_port.bigEndian)
        }
    }
}
package func run(
    _ executable: String, _ arguments: [String], environment: [String: String]? = nil,
    directory: URL? = nil, timeout: Double = 60, expected: Int32 = 0
) throws -> Data {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: executable)
    child.arguments = arguments
    child.environment = environment
    child.currentDirectoryURL = directory
    child.standardInput = FileHandle.nullDevice
    // A file prevents output-heavy tools from deadlocking on a full pipe.
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(
        "openhoot-test-output-\(UUID())")
    FileManager.default.createFile(atPath: output.path, contents: nil)
    let handle = try FileHandle(forWritingTo: output)
    defer {
        try? handle.close()
        try? FileManager.default.removeItem(at: output)
    }
    child.standardOutput = handle
    child.standardError = handle
    try child.run()
    do { try waitUntil("\(executable) exit", seconds: timeout) { !child.isRunning } } catch {
        kill(child.processIdentifier, SIGKILL)
        child.waitUntilExit()
        throw error
    }
    child.waitUntilExit()
    let data = try Data(contentsOf: output)
    try require(
        child.terminationReason == .exit && child.terminationStatus == expected,
        "\(executable) exited \(child.terminationStatus): \(String(decoding: data, as: UTF8.self))")
    return data
}

/// Synchronous bounded socket operations let fixtures send frames hidden by browser clients.
package final class TestSocket {
    package let fd: Int32
    package var buffered = Data()
    package private(set) var closed = false
    package init(port: Int) throws {
        fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw TestFailure("socket") }
        var noSignal: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size))
        var timeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = UInt16(port).bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
            }
        }
        if !connected {
            close(fd)
            throw TestFailure("connect port \(port)")
        }
    }
    deinit { close(fd) }
    package func write(_ data: Data) throws {
        try data.withUnsafeBytes { bytes in
            var sent = 0
            while sent < data.count {
                let count = send(fd, bytes.baseAddress!.advanced(by: sent), data.count - sent, 0)
                try require(count > 0, "socket write")
                sent += count
            }
        }
    }
    @discardableResult package func receive() throws -> Bool {
        if closed { return false }
        var descriptor = pollfd(fd: fd, events: Int16(POLLIN | POLLHUP), revents: 0)
        try require(poll(&descriptor, 1, 5000) > 0, "socket read deadline")
        var bytes = [UInt8](repeating: 0, count: 65536)
        let count = recv(fd, &bytes, bytes.count, 0)
        if count < 0 && errno == ECONNRESET {
            closed = true
            return false
        }
        try require(count >= 0, "socket receive")
        if count == 0 {
            closed = true
            return false
        }
        buffered.append(contentsOf: bytes.prefix(count))
        return true
    }
    package func header() throws -> String {
        let separator = Data("\r\n\r\n".utf8)
        while buffered.range(of: separator) == nil {
            try require(buffered.count < 65536, "HTTP header limit")
            try require(try receive(), "connection ended before HTTP headers")
        }
        let range = buffered.range(of: separator)!
        // A single read may include both the headers and a large diagnostics body.
        try require(range.lowerBound < 65536, "HTTP header limit")
        let header = String(decoding: buffered[..<range.lowerBound], as: UTF8.self)
        buffered = Data(buffered[range.upperBound...])
        return header
    }
}
package func http(
    _ port: Int, path: String = "/health", method: String = "GET", origin: String? = nil
)
    throws -> (Int, Data, String)
{
    let socket = try TestSocket(port: port)
    var lines = [
        "\(method) \(path) HTTP/1.1", "Host: 127.0.0.1:\(port)", "Connection: close",
        "Content-Length: 0",
    ]
    if let origin { lines.append("Origin: \(origin)") }
    try socket.write(Data((lines + ["", ""]).joined(separator: "\r\n").utf8))
    let header = try socket.header()
    while try socket.receive() {}
    let status = Int(header.split(separator: " ")[1])!
    return (status, socket.buffered, header)
}
package func checkDiagnostics(_ port: Int) throws {
    let (status, page, headers) = try http(port, path: "/debug")
    try require(status == 200, "Debug page status")
    try require(
        headers.lowercased().contains("content-type: text/html; charset=utf-8"), "Debug MIME type")
    try require(headers.lowercased().contains("cache-control: no-store"), "Debug cache policy")
    let html = String(decoding: page, as: UTF8.self)
    try require(html.hasPrefix("<!doctype html>"), "Debug HTML resource")
    try require(headers.contains("img-src 'self';"), "Debug page loads only local images")
    try require(
        html.contains(#"src="/debug/mark.svg""#) && html.contains(#"href="/debug/icon.svg""#),
        "Debug header and favicon use the bundled artwork")
    for path in ["/debug/icon.svg", "/debug/mark.svg"] {
        let (iconStatus, icon, iconHeaders) = try http(port, path: path)
        try require(
            iconStatus == 200 && iconHeaders.lowercased().contains("content-type: image/svg+xml"), "Debug icon response"
        )
        let root = try XMLDocument(data: icon, options: .nodeLoadExternalEntitiesNever).rootElement()
        try require(root?.localName == "svg" && root?.uri == "http://www.w3.org/2000/svg", "Debug icon SVG resource")
    }
    let (traceStatus, data, traceHeaders) = try http(port, path: "/api/trace")
    try require(traceStatus == 200 && traceHeaders.contains("application/json"), "Trace remains JSON")
    let trace = try object(data)
    try require(trace["backend"] as? String == "swift" && trace["tasks"] is [Any], "Real Swift trace")
}
package func object(_ data: Data) throws -> [String: Any] {
    guard let value = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw TestFailure("Expected JSON object")
    }
    return value
}
