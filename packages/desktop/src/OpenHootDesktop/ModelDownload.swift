import Darwin
import Foundation
import OpenHootInterface
import OpenHootModelLibrary
import Synchronization

/// The desktop fetches only the files and revisions in the bundled catalog. The installer
/// holds the staging lock and verifies the complete file before publishing the model.
enum ModelDownload {
    static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()

    static func transfer(for model: LocalSpeechModel, session: URLSession) -> ModelInstaller.Download? {
        guard model.isDownloadable else { return nil }
        // Buckets have no revision history. Each pinned source revision has its own directory.
        let directory = URL(string: "https://huggingface.co/buckets/OpenHoot/models/resolve")!
            .appending(component: model.familyID).appending(component: model.revision)
        return { file, part, progress in
            let url = directory.appending(component: file.name)
            try await ResumableTransfer.run(url, into: part, bytes: file.bytes, session: session, progress: progress)
        }
    }
}

/// Stream to disk on the session's serial delegate queue. An interrupted transfer leaves
/// its prefix in place for the next explicit download, including after a relaunch.
private final class ResumableTransfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let handle: FileHandle
    private let bytes: Int64
    private let report: @Sendable (Int64) -> Void
    private let continuation: CheckedContinuation<Void, Error>
    private var written: Int64
    private var lastReport: Int64
    private var failure: Error?

    private init(
        handle: FileHandle, offset: Int64, bytes: Int64, progress: @escaping @Sendable (Int64) -> Void,
        continuation: CheckedContinuation<Void, Error>
    ) {
        self.handle = handle
        self.bytes = bytes
        self.report = progress
        self.continuation = continuation
        written = offset
        lastReport = offset
    }

    static func run(
        _ url: URL, into part: URL, bytes: Int64, session: URLSession,
        progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        try Task.checkCancellation()
        let fd = open(part.path, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK, 0o600)
        guard fd >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1 else {
            throw CocoaError(.fileWriteNoPermission)
        }
        // A failed connection or rejected range with no bytes is not a resumable installation.
        defer {
            if fstat(fd, &info) == 0, info.st_size == 0 { try? FileManager.default.removeItem(at: part) }
        }
        if info.st_size > bytes { try handle.truncate(atOffset: 0) }
        let offset = Int64(try handle.seekToEnd())
        if offset == bytes {
            progress(bytes)
            return
        }
        var request = URLRequest(url: url)
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        let task = session.dataTask(with: request)
        // Install the continuation before cancellation can reach the task.
        let active = Mutex<URLSessionTask?>(nil)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                task.delegate = ResumableTransfer(
                    handle: handle, offset: offset, bytes: bytes, progress: progress, continuation: continuation)
                active.withLock { $0 = task }
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            active.withLock { $0 }?.cancel()
        }
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let http = response as? HTTPURLResponse
        let status = http?.statusCode ?? 0
        do {
            switch status {
            case 206
            where written > 0
                && http?.value(forHTTPHeaderField: "Content-Range") == "bytes \(written)-\(bytes - 1)/\(bytes)":
                break
            case 200:
                // A server that ignores Range is sending the entire file again.
                try handle.truncate(atOffset: 0)
                try handle.seek(toOffset: 0)
                written = 0
            default:
                if status == 206 || status == 416 { try handle.truncate(atOffset: 0) }
                throw DownloadError(status: status)
            }
            lastReport = written
            report(written)
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            guard data.count <= bytes - written else { throw URLError(.dataLengthExceedsMaximum) }
            try handle.write(contentsOf: data)
            written += Int64(data.count)
            if written == bytes || written - lastReport >= 1_048_576 {
                lastReport = written
                report(written)
            }
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error {
            continuation.resume(throwing: error)
        } else if written != bytes {
            continuation.resume(throwing: URLError(.networkConnectionLost))
        } else {
            continuation.resume()
        }
    }

    private struct DownloadError: LocalizedError {
        let status: Int
        var errorDescription: String? {
            L10n.text("模型下载失败（HTTP \(status)）。", "Model download failed (HTTP \(status)).")
        }
    }
}
