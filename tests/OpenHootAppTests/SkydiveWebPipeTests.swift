import Darwin
import Foundation
import Testing

@testable import OpenHootDesktop

@MainActor
struct SkydiveWebPipeTests {
    private func path() -> String {
        FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
    }

    private func frame(_ text: String) -> Data {
        var length = UInt32(text.utf8.count)
        return Data(bytes: &length, count: 4) + text.utf8
    }

    private func wait(_ until: () -> Bool) async throws {
        let end = ContinuousClock.now + .milliseconds(500)
        while !until(), .now < end { try await Task.sleep(for: .milliseconds(2)) }
        try #require(until())
    }

    @Test func receivesFragmentedAndBatchedFramesAndEchoesOnlyToTheSource() async throws {
        let path = path()
        defer { unlink(path + ".lock") }
        let server = SkydiveWebPipe(path: path)
        defer { server.stop() }
        var clients = [UUID]()
        var frames = [Data]()
        var disconnected = [UUID]()
        let started = server.start { [weak server] id, data in
            guard let data else { return disconnected.append(id) }
            if clients.contains(id) {
                frames.append(data)
                server?.send(data, to: id)
            } else {
                #expect(data == Data(String(getppid()).utf8))
                clients.append(id)
            }
        }
        try #require(started)
        let fd = try #require(SkydiveWebPipe.connectRelay(at: path))
        let first = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try await wait { clients.count == 1 }
        let second = try #require(SkydiveWebPipe.connectRelay(at: path))
        defer { close(second) }
        try await wait { clients.count == 2 }
        let alpha = #"{"label":"提交"}"#
        let beta = #"{"version":3}"#
        let sent = frame(alpha) + frame(beta)
        try first.write(contentsOf: sent.prefix(3))
        try await Task.sleep(for: .milliseconds(5))
        #expect(frames.isEmpty)
        try first.write(contentsOf: sent.dropFirst(3))
        var reply = Data()
        var buffer = [UInt8](repeating: 0, count: 256)
        try await wait {
            let count = recv(fd, &buffer, buffer.count, MSG_DONTWAIT)
            if count > 0 { reply.append(contentsOf: buffer.prefix(count)) }
            return reply.count >= sent.count
        }
        #expect(reply == sent)
        #expect(frames == [Data(alpha.utf8), Data(beta.utf8)])
        #expect(recv(second, &buffer, buffer.count, MSG_DONTWAIT) == -1)
        try first.close()
        try await wait { disconnected == [clients[0]] }
        server.stop()
        #expect(disconnected == clients)
        #expect(SkydiveWebPipe.connectRelay(at: path) == nil)
    }

    @Test func rejectsInvalidLengthsAndCannotReplaceAnActiveListener() async throws {
        let path = path()
        defer { unlink(path + ".lock") }
        let server = SkydiveWebPipe(path: path)
        defer { server.stop() }
        var packets = [Data?]()
        try #require(server.start { _, data in packets.append(data) })
        let second = SkydiveWebPipe(path: path)
        defer { second.stop() }
        #expect(!second.start { _, _ in Issue.record("Duplicate listener") })
        for value in [UInt32.zero, UInt32(1 << 20) + 1] {
            var length = value
            let fd = try #require(SkydiveWebPipe.connectRelay(at: path))
            defer { close(fd) }
            let sent = write(fd, &length, 4)
            #expect(sent == 4)
            try await wait { packets.count >= 2 }
            #expect(packets == [Data(String(getppid()).utf8), nil])
            packets.removeAll()
        }
        server.stop()
        #expect(second.start { _, _ in })
    }
}
