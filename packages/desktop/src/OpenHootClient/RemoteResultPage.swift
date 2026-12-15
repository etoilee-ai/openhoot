import Foundation
import OpenHootContracts
import OpenHootPageRendering

@MainActor
package protocol SavedPageLoading: AnyObject {
    var renderer: HTMLPageRenderer { get }
    func load(title: String) async throws
    func disconnect()
}

/// Load a saved page over the local helper connection. Older helpers may stream it in parts.
@MainActor
package final class RemoteResultPage: SavedPageLoading {
    package let renderer = HTMLPageRenderer()
    private let client: CoreClient
    private let task: TaskSnapshot
    private var observer: UUID?
    private var completion: CheckedContinuation<Void, Error>?
    private let requestID = UUID()
    private var attempt: UUID?
    private var html = ""
    private var receivedPage: ResultPage?
    private var awaitingSnapshot = false

    package init(client: CoreClient, task: TaskSnapshot) {
        self.client = client
        self.task = task
    }

    package func load(title: String) async throws {
        try Task.checkCancellation()
        guard completion == nil else { throw GenerativeUIError.operationInProgress }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                observer = client.observePages(
                    command: .pageGenerate(
                        id: task.id, revision: task.revision ?? 1, retry: false,
                        requestID: requestID)
                ) { [weak self] page in self?.receive(page, title: title) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.disconnect() }
        }
    }

    private func receive(_ page: ResultPage, title: String) {
        guard page.taskID == task.id, page.revision == (task.revision ?? 1), completion != nil
        else {
            return
        }
        guard let resolved = page.resolving(after: receivedPage) else {
            if !awaitingSnapshot {
                awaitingSnapshot = true
                client.send(
                    .pageGenerate(
                        id: task.id, revision: task.revision ?? 1, retry: false,
                        requestID: requestID))
            }
            return
        }
        let page = resolved
        awaitingSnapshot = false
        receivedPage = page
        if attempt != page.attempt || !page.html.hasPrefix(html) {
            attempt = page.attempt
            html = ""
            renderer.beginStream(title: title, revision: page.attempt)
        }
        let suffix = String(page.html.dropFirst(html.count))
        if !suffix.isEmpty { renderer.appendHTML(suffix) }
        html = page.html
        switch page.status {
        case .running: break
        case .done:
            renderer.finishStream()
            finish(page.storageError.map { GenerativeUIError.message($0) })
        case .failed:
            renderer.finishStream()
            finish(GenerativeUIError.message(page.error ?? "Could not load the saved page"))
        case .cancelled:
            renderer.finishStream()
            finish(CancellationError())
        }
    }

    private func finish(_ error: Error?) {
        let continuation = completion
        completion = nil
        if let observer {
            client.removePageObserver(observer)
            self.observer = nil
        }
        if let error { continuation?.resume(throwing: error) } else { continuation?.resume() }
    }

    package func disconnect() {
        finish(CancellationError())
    }
}
