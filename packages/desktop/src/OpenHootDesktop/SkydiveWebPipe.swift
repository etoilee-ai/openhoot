import Darwin
import Foundation
import OpenHootConfiguration
import OpenHootContracts

/// Chrome starts a copy of this executable with stdin/stdout connected to the extension.
/// Forward the native frames to the listening app without launching a second UI or helper.
@MainActor
package final class SkydiveWebPipe {
    private static let origin = "chrome-extension://bjpldfildngfmpjafllkldcmpnpkfcjn/"
    private static let limit = 1 << 20
    private static let executable = RuntimeLease.Owner.process(getpid())?.executable
    private static var endpoint: String {
        let digest = SkydiveSurfaceInfo.digest(executable ?? "").prefix(24)
        return FileManager.default.temporaryDirectory.appending(path: "openhoot-\(digest).sock").path
    }

    package static func answerIfAsked() {
        let arguments = CommandLine.arguments.dropFirst()
        guard arguments.first?.hasPrefix("chrome-extension://") == true else { return }
        guard arguments.elementsEqual([origin]), let socket = connectRelay(at: endpoint) else { exit(1) }
        // The relay has no other responsibilities. EOF on either side ends both directions.
        signal(SIGPIPE, SIG_IGN)
        DispatchQueue.global().async { copyStream(STDIN_FILENO, socket) }
        copyStream(socket, STDOUT_FILENO)
    }

    nonisolated private static func copyStream(_ source: Int32, _ target: Int32) -> Never {
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = read(source, &buffer, buffer.count)
            if count < 0 && errno == EINTR { continue }
            guard count > 0 else { _exit(count == 0 ? 0 : 1) }
            var offset = 0
            while offset < count {
                let sent = buffer.withUnsafeBytes { write(target, $0.baseAddress! + offset, count - offset) }
                if sent < 0 && errno == EINTR { continue }
                guard sent > 0 else { _exit(1) }
                offset += sent
            }
        }
    }

    /// Limit both ends to the same account and installation. The browser PID comes from
    /// the relay's kernel process record, never from page or extension data.
    private static func peer(_ fd: Int32) -> RuntimeLease.Owner? {
        var uid = uid_t.max
        var gid = gid_t.max
        var pid = pid_t()
        var size = socklen_t(MemoryLayout.size(ofValue: pid))
        guard getpeereid(fd, &uid, &gid) == 0, uid == geteuid(),
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0,
            let process = RuntimeLease.Owner.process(pid), process.executable == executable
        else { return nil }
        return process
    }

    private static func openSocket(
        at path: String, _ operation: (Int32, UnsafePointer<sockaddr>, socklen_t) -> Int32
    ) -> Int32? {
        var address = sockaddr_un()
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { return nil }
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        let length = socklen_t(address.sun_len)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
            withUnsafePointer(
                to: &address,
                {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { operation(fd, $0, length) }
                }) == 0
        else {
            close(fd)
            return nil
        }
        return fd
    }

    static func connectRelay(at path: String) -> Int32? {
        guard let fd = openSocket(at: path, connect) else { return nil }
        guard peer(fd) != nil else {
            close(fd)
            return nil
        }
        return fd
    }

    private final class Client {
        let channel: DispatchIO
        var buffer = Data()
        var queued = 0

        init(_ fd: Int32) {
            channel = DispatchIO(type: .stream, fileDescriptor: fd, queue: .main) { _ in close(fd) }
            channel.setLimit(lowWater: 1)
            channel.setLimit(highWater: 64 * 1024)
        }

        deinit { channel.close(flags: .stop) }
    }

    private let path: String
    private var listener: DispatchSourceRead?
    private var lease: Int32 = -1
    private var clients: [UUID: Client] = [:]
    private var receive: (@MainActor (UUID, Data?) -> Void)?

    package convenience init() { self.init(path: Self.endpoint) }
    init(path: String) { self.path = path }
    isolated deinit { stop() }

    @discardableResult
    package func start(receive: @escaping @MainActor (UUID, Data?) -> Void) -> Bool {
        stop()
        // Only the lock holder may reclaim a stale socket after a crash.
        let lock = open(path + ".lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_EXLOCK | O_NONBLOCK | O_CLOEXEC, 0o600)
        guard lock >= 0 else { return false }
        var existing = stat()
        if lstat(path, &existing) == 0 {
            guard existing.st_mode & S_IFMT == S_IFSOCK, existing.st_uid == geteuid(), unlink(path) == 0 else {
                close(lock)
                return false
            }
        }
        guard let fd = Self.openSocket(at: path, bind) else {
            close(lock)
            return false
        }
        guard chmod(path, 0o600) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0, listen(fd, 8) == 0 else {
            close(fd)
            unlink(path)
            close(lock)
            return false
        }
        self.receive = receive
        lease = lock
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated { self?.acceptClient(fd) }
        }
        listener = source
        source.activate()
        return true
    }

    private func acceptClient(_ socket: Int32) {
        guard listener?.handle == UInt(socket) else { return }
        let fd = accept(socket, nil, nil)
        guard fd >= 0 else { return }
        guard clients.count < 8, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETNOSIGPIPE, 1) == 0,
            let relay = Self.peer(fd)
        else {
            close(fd)
            return
        }
        let id = UUID()
        let client = Client(fd)
        clients[id] = client
        client.channel.read(offset: 0, length: .max, queue: .main) { [weak self] done, bytes, error in
            MainActor.assumeIsolated {
                if let bytes { self?.readFrames(Data(bytes), from: id) }
                if done || error != 0 { self?.disconnect(id) }
            }
        }
        receive?(id, Data(String(relay.parentPID).utf8))
    }

    private func readFrames(_ bytes: Data, from id: UUID) {
        guard let client = clients[id] else { return }
        client.buffer.append(bytes)
        while clients[id] != nil, client.buffer.count >= 4 {
            let size = client.buffer.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
            guard (1...Self.limit).contains(size) else {
                disconnect(id)
                return
            }
            guard client.buffer.count >= size + 4 else { return }
            let data = client.buffer.dropFirst(4).prefix(size)
            client.buffer.removeFirst(size + 4)
            receive?(id, Data(data))
        }
    }

    package func send(_ data: Data, to client: UUID) {
        guard let connection = clients[client] else { return }
        guard (1...Self.limit).contains(data.count), connection.queued + data.count <= 2 * Self.limit else {
            disconnect(client)
            return
        }
        var count = UInt32(data.count)
        var frame = Data(bytes: &count, count: 4)
        frame.append(data)
        connection.queued += data.count
        let bytes = frame.withUnsafeBytes { DispatchData(bytes: $0) }
        connection.channel.write(offset: 0, data: bytes, queue: .main) { [weak self] done, _, error in
            MainActor.assumeIsolated {
                if done { self?.clients[client]?.queued -= data.count }
                if error != 0 { self?.disconnect(client) }
            }
        }
    }

    private func disconnect(_ id: UUID) {
        if clients.removeValue(forKey: id) != nil { receive?(id, nil) }
    }

    package func stop() {
        guard let listener else { return }
        listener.cancel()
        self.listener = nil
        unlink(path)
        close(lease)
        lease = -1
        let ids = clients.keys
        clients.removeAll()
        let notify = receive
        receive = nil
        for id in ids { notify?(id, nil) }
    }
}
