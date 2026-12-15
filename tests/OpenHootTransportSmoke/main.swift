import CryptoKit
import Darwin
import Foundation
import OpenHootTestSupport

final class WireClient {
    let socket: TestSocket
    let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
    var frames: [(UInt8, Data)] = []
    init(port: Int, origin: String? = nil, accepted: Bool = true, path: String = "/openhoot", localToken: String? = nil)
        throws
    {
        socket = try TestSocket(port: port)
        var headers = [
            "GET \(path) HTTP/1.1", "Host: 127.0.0.1:\(port)", "Upgrade: websocket",
            "Connection: Upgrade", "Sec-WebSocket-Version: 13", "Sec-WebSocket-Key: \(key)",
        ]
        if let origin { headers.append("Origin: \(origin)") }
        if let localToken { headers.append("X-OpenHoot-Local-Token: \(localToken)") }
        try socket.write(Data((headers + ["", ""]).joined(separator: "\r\n").utf8))
        let response: String
        do { response = try socket.header() } catch {
            if !accepted && socket.closed { return }
            throw error
        }
        let status = Int(response.split(separator: " ")[1])
        if accepted {
            try require(status == 101, "WebSocket upgrade")
            let accept = Data(
                Insecure.SHA1.hash(data: Data((key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").utf8))
            ).base64EncodedString()
            try require(response.contains(accept), "WebSocket accept key")
        } else {
            try require(status == 403 || status == 404, "External origin was accepted")
        }
    }
    func send(_ opcode: UInt8, _ payload: Data, final: Bool = true) throws {
        var frame = Data([opcode | (final ? 0x80 : 0)])
        if payload.count < 126 {
            frame.append(0x80 | UInt8(payload.count))
        } else if payload.count <= 65535 {
            frame.append(0x80 | 126)
            frame.append(contentsOf: [UInt8(payload.count >> 8), UInt8(payload.count & 255)])
        } else {
            frame.append(0x80 | 127)
            for shift in stride(from: 56, through: 0, by: -8) {
                frame.append(UInt8((UInt64(payload.count) >> shift) & 255))
            }
        }
        let mask: [UInt8] = [0x13, 0x27, 0x41, 0x59]
        frame.append(contentsOf: mask)
        frame.append(contentsOf: payload.enumerated().map { $0.element ^ mask[$0.offset % 4] })
        try socket.write(frame)
    }
    func readFrames() throws {
        while true {
            let bytes = [UInt8](socket.buffered)
            guard bytes.count >= 2 else { return }
            try require(bytes[1] & 0x80 == 0, "Server frames must be unmasked")
            var size = Int(bytes[1] & 127)
            var header = 2
            if size == 126 {
                guard bytes.count >= 4 else { return }
                size = Int(bytes[2]) * 256 + Int(bytes[3])
                header = 4
            } else if size == 127 {
                guard bytes.count >= 10 else { return }
                var large: UInt64 = 0
                for byte in bytes[2..<10] { large = large * 256 + UInt64(byte) }
                try require(large <= 32 * 1024 * 1024, "Server frame bound")
                size = Int(large)
                header = 10
            }
            guard bytes.count >= header + size else { return }
            frames.append((bytes[0] & 15, Data(bytes[header..<header + size])))
            socket.buffered = Data(bytes[(header + size)...])
        }
    }
    func frame(_ opcode: UInt8, type: String? = nil) throws -> Data {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            try readFrames()
            for index in frames.indices where frames[index].0 == opcode {
                if let type, try object(frames[index].1)["type"] as? String != type { continue }
                return frames.remove(at: index).1
            }
            try require(try socket.receive(), "Connection closed before expected frame")
        }
        throw TestFailure("Expected frame did not arrive")
    }
}

func testTransport() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent("openhoot-native-wire-\(UUID())")
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: directory) }
    let port = try unusedPort()
    let child = Process()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
    child.environment = [
        "HOME": directory.path, "OPENHOOT_HOME": directory.path,
        // This harness exercises journal pagination even when testing a packaged release.
        "OPENHOOT_TRACE_REQUESTS": "1",
        "OPENHOOT_PORT": String(port), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
    ]
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.standardError
    try child.run()
    defer {
        if child.isRunning {
            child.terminate()
            if (try? waitUntil("helper exit", seconds: 8, { !child.isRunning })) == nil {
                kill(child.processIdentifier, SIGKILL)
            }
            child.waitUntilExit()
        }
    }
    var health: [String: Any] = [:]
    try waitUntil("helper health", seconds: 10) {
        try require(child.isRunning, "helper exited before listening")
        guard let response = try? http(port), let value = try? object(response.1) else { return false }
        health = value
        return true
    }
    try require(health["backend"] as? String == "swift", "backend")
    try require(health["pid"] as? Int32 == child.processIdentifier, "helper PID")
    try require(health["capture"] as? String == "off", "initial capture")
    try checkDiagnostics(port)
    do {
        let framing = try TestSocket(port: port)
        framing.buffered = Data("HTTP/1.1 200 OK\r\n\r\n".utf8) + Data(repeating: 120, count: 70000)
        try require(
            try framing.header() == "HTTP/1.1 200 OK", "Body bytes do not count toward the header limit")
        try require(framing.buffered.count == 70000, "Header parsing preserves the complete body")
        framing.buffered = Data(repeating: 120, count: 65536) + Data("\r\n\r\n".utf8)
        try require((try? framing.header()) == nil, "Oversized actual headers are still refused")
    }
    try require(try http(port, path: "/api/diagnostics/hotwords").0 == 404, "Removed dictionary route is unavailable")
    let journalIndex = try http(port, path: "/api/diagnostics/runs")
    try require(journalIndex.0 == 200, "Journal index")
    let journalRuns = try object(journalIndex.1)["runs"] as! [[String: Any]]
    try require(!journalRuns.isEmpty, "Current run is indexed")
    let journalID = journalRuns[0]["id"] as! String
    let journalPage = try http(port, path: "/api/diagnostics/runs/\(journalID)/events")
    try require(journalPage.0 == 200, "Journal page")
    let liveUpdate = try http(port, path: "/api/diagnostics/live")
    try require(liveUpdate.0 == 200, "Live diagnostics snapshot")
    let liveCursor = try object(liveUpdate.1)["updateCursor"] as! String
    let heartbeat = try http(port, path: "/api/diagnostics/live?after=\(liveCursor)")
    try require(heartbeat.0 == 200, "Idle long poll returns a bounded heartbeat")
    try require(
        try http(port, path: "/api/diagnostics/live", origin: "https://example.com").0 == 403,
        "External origin cannot inspect live diagnostics")
    try require(
        try http(port, path: "/api/diagnostics/runs", origin: "https://example.com").0 == 403,
        "External origin cannot inspect payloads")
    try require(
        try http(port, path: "/api/diagnostics/runs", origin: "http://127.0.0.1:1").0 == 403,
        "Other loopback origin cannot inspect payloads")
    try require(
        try http(port, path: "/api/diagnostics/runs", origin: "http://127.0.0.1:\(port)").0 == 200,
        "Same origin can inspect payloads")
    let rebound = try TestSocket(port: port)
    try rebound.write(
        Data(
            "GET /api/diagnostics/runs HTTP/1.1\r\nHost: attacker.example:\(port)\r\nConnection: close\r\n\r\n"
                .utf8))
    try require(try rebound.header().contains("403"), "Non-loopback Host is refused")
    try require(try http(port, path: "/debug", method: "POST").0 == 404, "Debug is read-only")
    print("PASS bundled HTML diagnostics and JSON trace")
    let client = try WireClient(port: port)
    let snapshot = try object(client.frame(1, type: "snapshot"))
    try require(
        (snapshot["tasks"] as? [Any])?.isEmpty == true && snapshot["transcript"] is NSNull,
        "empty snapshot")
    try require(
        (snapshot["state"] as? [String: Any])?["capture"] as? String == "off",
        "initial snapshot capture")
    try require(
        (snapshot["state"] as? [String: Any])?["protocolVersion"] as? Int == 6,
        "desktop helper advertises the local record protocol")
    let command = Data("{\"type\":\"capture.start\",\"kind\":\"dictation\",\"text\":\"中文\"}".utf8)
    let split = command.range(of: Data("中".utf8))!.lowerBound + 1
    try client.send(1, command.prefix(split), final: false)
    try client.send(9, Data("wire-ping".utf8))
    try client.send(0, command.suffix(from: split))
    let state = try object(client.frame(1, type: "state"))["state"] as! [String: Any]
    try require(state["capture"] as? String == "off", "a missing transcription model must stop capture")
    try require(
        (state["problems"] as? [[String: Any]])?.contains { $0["code"] as? String == "speech.local_failed" } == true,
        "Missing local model must be reported")
    try require(try client.frame(10) == Data("wire-ping".utf8), "interleaved pong")
    try client.send(2, Data(repeating: 0, count: 320))
    try require(try object(http(port).1)["capture"] as? String == "off", "PCM cannot start capture")
    print("PASS snapshot, fragmented UTF-8, ping and local transcription setup")

    let pageRequestID = UUID().uuidString
    try client.send(
        1,
        JSONSerialization.data(withJSONObject: [
            "type": "page.generate", "id": "missing-task", "revision": 1, "retry": true,
            "requestID": pageRequestID,
        ]))
    let page = try object(client.frame(1, type: "result.page"))["page"] as! [String: Any]
    try require(
        page["status"] as? String == "failed" && page["attempt"] as? String == pageRequestID,
        "page request identity and explicit missing-result failure")
    print("PASS typed page request and failure event without provider calls")

    _ = try WireClient(port: port, origin: "https://outside.invalid", accepted: false)
    _ = try WireClient(port: port, accepted: false, path: "/island")
    try require(
        try http(port, path: "/api/trace", method: "POST", origin: "https://outside.invalid").0 == 403,
        "external POST")
    try require(
        try http(port, path: "/api/replay", method: "POST", origin: "http://localhost:\(port)").0
            == 404, "removed replay route")
    print("PASS external origin isolation and removed replay route")

    for payload in [Data(repeating: 0, count: 1024 * 1024 + 1), Data([0xff])] {
        let invalid = try WireClient(port: port)
        // An oversized frame can be refused from its header before the body finishes writing.
        try? invalid.send(1, payload)
        while try invalid.socket.receive() {}
        try require(invalid.socket.closed, "invalid connection must close")
    }
    try require(try http(port).0 == 200, "invalid connection must not stop server")
    print("PASS oversized and invalid UTF-8 frames")
    child.terminate()
    try waitUntil("SIGTERM", seconds: 8) { !child.isRunning }
    child.waitUntilExit()
    try require(child.terminationStatus == 0 && child.terminationReason == .exit, "graceful exit")
    while try client.socket.receive() {}
    try require((try? TestSocket(port: port)) == nil, "port must be released")
    print("PASS active socket closure and port release on SIGTERM")
}
func testParentAuthorization() throws {
    let files = FileManager.default
    let directory = files.temporaryDirectory.appendingPathComponent("openhoot-pipe-test-\(UUID())")
    try files.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: directory) }
    let port = try unusedPort()
    let token = UUID().uuidString
    let child = Process()
    let pipe = Pipe()
    child.executableURL = URL(fileURLWithPath: CommandLine.arguments[1])
    child.environment = [
        "OPENHOOT_HOME": directory.path, "OPENHOOT_PORT": String(port), "OPENHOOT_PARENT_PIPE": "1",
        "PATH": "/usr/bin:/bin",
    ]
    child.standardInput = pipe
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.standardError
    try child.run()
    try pipe.fileHandleForReading.close()
    defer {
        try? pipe.fileHandleForWriting.close()
        if child.isRunning {
            child.terminate()
            child.waitUntilExit()
        }
    }
    func write(_ frame: [String: Any]) throws {
        try pipe.fileHandleForWriting.write(contentsOf: JSONSerialization.data(withJSONObject: frame) + Data([10]))
    }
    try write(["kind": "bootstrap", "localToken": token])
    try waitUntil("parent-authorized helper", seconds: 10) { (try? http(port).0) == 200 }
    _ = try WireClient(port: port, accepted: false)
    _ = try WireClient(port: port, accepted: false, localToken: "wrong")
    let early = try WireClient(port: port, localToken: token)
    _ = try early.frame(1, type: "snapshot")
    try require(
        try http(port, path: "/api/models/intent/codex").0 == 403,
        "A model catalog request needs the parent token")
    let detector = try object(http(port).1)["detector"]
    try require(detector is NSNull, "No task provider may start")
    func codexTaskModel() throws -> [String: Any] {
        let report = try object(early.frame(1, type: "executors"))["executors"] as? [String: Any]
        let agents = report?["executors"] as? [[String: Any]]
        guard let model = agents?.first(where: { $0["id"] as? String == "codex" })?["taskModel"] as? [String: Any]
        else { throw TestFailure("Missing Codex task model in the helper snapshot") }
        return model
    }
    try require(try codexTaskModel()["defaultModel"] as? String == "default", "Fresh tasks follow the Codex CLI model")
    try early.send(1, Data(#"{"type":"executor.setModel","executor":"codex","model":"fixture-task-model"}"#.utf8))
    try require(try codexTaskModel()["selected"] as? String == "fixture-task-model", "Selection acknowledged")
    try early.send(
        1,
        Data(
            #"{"type":"executor.setModel","executor":"codex","model":null,"tuning":{"effort":"high","fast":false}}"#
                .utf8))
    let tuned = try codexTaskModel()
    try require((tuned["tuning"] as? [String: Any])?["fast"] as? Bool == false, "Fast change acknowledged")
    let trace = try object(http(port, path: "/api/trace").1)
    let config = trace["executorConfig"] as? [String: Any]
    try require(
        config?["model"] as? String == "fixture-task-model" && config?["effort"] as? String == "high"
            && config?["serviceTier"] as? String == "default" && config?["fast"] as? Bool == false,
        "Effective task options in diagnostics")
    try early.send(1, Data(#"{"type":"executor.setModel","executor":"codex","model":null}"#.utf8))
    let restored = try codexTaskModel()
    try require(restored["selected"] == nil && restored["tuning"] == nil, "Restored task defaults")
    print("PASS task model, effort, Fast, diagnostics and restore over the local App/helper protocol")
    // The isolated data folder has no transcription model installed.
    try early.send(1, Data("{\"type\":\"capture.start\",\"kind\":\"dictation\"}".utf8))
    let refused = try object(early.frame(1, type: "state"))["state"] as! [String: Any]
    try require(
        refused["capture"] as? String == "off", "an App-hosted core reports missing transcription models immediately")
    try require(refused["error"] is String, "a capture that cannot transcribe says so")
    try write(["kind": "bindings"])
    let connected = try WireClient(port: port, localToken: token)
    try pipe.fileHandleForWriting.close()
    try waitUntil("pipe EOF shuts down orphan", seconds: 8) { !child.isRunning }
    child.waitUntilExit()
    try require(child.terminationReason == .exit && child.terminationStatus == 0, "Parent loss must exit gracefully")
    while try connected.socket.receive() {}
    try require((try? TestSocket(port: port)) == nil, "Parent loss must release the port")
    print("PASS private parent pipe, local connector updates, orphan shutdown and port release")
}
do {
    try testTransport()
    try testParentAuthorization()
    try testRuntimeOwnership()
} catch {
    fputs("Transport check failed: \(error)\n", stderr)
    exit(1)
}
