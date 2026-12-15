// The macOS App and its helper share the data directory across processes.
#if os(macOS)
    import Darwin
    import Foundation

    /// A kernel-held lease, not a PID file: a crash releases it and stale metadata never owns it.
    /// App and core have separate leases so the core protects storage until shutdown has finished.
    package final class RuntimeLease {
        package struct Owner: Codable, Sendable {
            package let pid: Int32
            package let parentPID: Int32
            package let startSeconds: UInt64
            package let startMicroseconds: UInt64
            package let executable: String
            package let id: String
            package var stopping = false

            package var isRunning: Bool {
                guard let current = Self.process(pid) else { return false }
                return current.startSeconds == startSeconds
                    && current.startMicroseconds == startMicroseconds
                    && current.executable == executable
            }

            package static func process(_ pid: Int32) -> Owner? {
                var info = proc_bsdinfo()
                guard
                    proc_pidinfo(
                        pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout.size(ofValue: info))) > 0
                else { return nil }
                var path = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
                guard proc_pidpath(pid, &path, UInt32(path.count)) > 0 else { return nil }
                return Owner(
                    pid: pid, parentPID: Int32(info.pbi_ppid), startSeconds: info.pbi_start_tvsec,
                    startMicroseconds: info.pbi_start_tvusec,
                    executable: String(
                        decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self),
                    id: UUID().uuidString.lowercased())
            }
        }

        package enum Failure: LocalizedError {
            case busy(Owner?)
            case unavailable
            package var errorDescription: String? {
                switch self {
                case .busy: "Another OpenHoot process is still using this data directory."
                case .unavailable: "OpenHoot could not lock its runtime directory. Check its permissions."
                }
            }
        }

        private let descriptor: Int32
        package private(set) var owner: Owner

        package func markStopping() throws {
            owner.stopping = true
            let data = try JSONEncoder().encode(owner)
            guard lseek(descriptor, 0, SEEK_SET) == 0, ftruncate(descriptor, 0) == 0 else {
                throw Failure.unavailable
            }
            try FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).write(contentsOf: data)
        }

        package static func check(home: URL, name: String) throws {
            let path = home.appendingPathComponent(".runtime/\(name).lock")
            let fd = open(path.path, O_RDWR | O_NOFOLLOW | O_CLOEXEC)
            guard fd >= 0 else {
                if errno == ENOENT { return }
                throw Failure.unavailable
            }
            defer { close(fd) }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                guard errno == EWOULDBLOCK else { throw Failure.unavailable }
                let data =
                    try FileHandle(fileDescriptor: fd, closeOnDealloc: false).read(upToCount: 4096)
                    ?? Data()
                throw Failure.busy(try? JSONDecoder().decode(Owner.self, from: data))
            }
        }

        package init(home: URL, name: String) throws {
            precondition(name == "app" || name == "core")
            let directory = home.appendingPathComponent(".runtime", isDirectory: true)
            try FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            let folder = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard folder >= 0 else { throw Failure.unavailable }
            defer { close(folder) }
            let fd = openat(folder, "\(name).lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
            guard fd >= 0 else { throw Failure.unavailable }
            var keep = false
            defer { if !keep { close(fd) } }
            var status = stat()
            guard fstat(fd, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
                status.st_uid == getuid(), status.st_nlink == 1
            else { throw Failure.unavailable }
            guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
                guard errno == EWOULDBLOCK else { throw Failure.unavailable }
                let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
                let data = try handle.read(upToCount: 4096) ?? Data()
                throw Failure.busy(try? JSONDecoder().decode(Owner.self, from: data))
            }
            guard let owner = Owner.process(getpid()), ftruncate(fd, 0) == 0 else {
                throw Failure.unavailable
            }
            try FileHandle(fileDescriptor: fd, closeOnDealloc: false).write(
                contentsOf: JSONEncoder().encode(owner))
            self.owner = owner
            descriptor = fd
            keep = true
        }

        deinit { close(descriptor) }  // Never unlink: another process may already have opened this inode.
    }
#endif
