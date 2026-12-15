import AppKit
import Observation
import OpenHootClient
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

/// The session loads a saved page independently of the window that displays it.
@MainActor @Observable
package final class ResultPageSession {
    package let task: TaskSnapshot
    package let id: TaskResultID
    package private(set) var loader: (any SavedPageLoading)?
    package private(set) var loading = false
    /// The original text stays visible if loading or rendering fails.
    package private(set) var failed = false
    @ObservationIgnored private var operation: Task<Void, Never>?
    @ObservationIgnored var onFinished: (() -> Void)?
    @ObservationIgnored var onRenderer: ((HTMLPageRenderer) -> Void)?
    @ObservationIgnored var onProblem: (() -> Void)?

    package init(task: TaskSnapshot) {
        self.task = task
        id = TaskResultID(task)
    }

    package func start(factory: @escaping () throws -> any SavedPageLoading) {
        guard operation == nil, loader == nil, task.resultText != nil else { return }
        do {
            let loader = try factory()
            self.loader = loader
            loader.renderer.onFailure = { [weak self] _, _ in self?.fail() }
            onRenderer?(loader.renderer)
            loading = true
            operation = Task { [weak self] in
                guard let self else { return }
                do { try await loader.load(title: task.title) } catch {
                    if !Task.isCancelled { fail() }
                }
                // Release the subscription while keeping the rendered page.
                loader.disconnect()
                loading = false
                operation = nil
                onFinished?()
            }
        } catch {
            fail()
        }
    }

    private func fail() {
        guard !failed else { return }
        failed = true
        onProblem?()
    }

    package func stop() {
        operation?.cancel()
        loader?.disconnect()
        loader?.renderer.clear()
        operation = nil
        loading = false
    }
}
