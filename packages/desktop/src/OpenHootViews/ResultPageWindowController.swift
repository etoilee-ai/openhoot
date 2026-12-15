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
@MainActor
package final class ResultPageWindowController {
    private var tracker = TaskResultTracker()
    private var lifecycle = TaskResultLifecycle()
    package var onUpdate: ((CoreMessage, [String: ResultPage.Status]) -> Void)?
    /// The page states changed without a task update, as when a page opened by hand failed.
    package var onPhasesChanged: (([String: ResultPage.Status]) -> Void)?
    /// The person rated the task of a page in the result window.
    package var onFeedback: ((TaskSnapshot, TaskFeedbackChoice) -> Void)?
    /// An explicit request to open a result page, including a page already loaded.
    package var onOpenedByUser: (() -> Void)?
    /// A new page waited while the person typed and is complete while they still type.
    package var onPageReady: ((TaskSnapshot) -> Void)?
    private var sessions: [TaskResultID: ResultPageSession] = [:]
    private(set) var resultWindow: ResultPageWindow?
    private var currentTasks: Set<String> = []
    private let makeLoader: (TaskSnapshot) throws -> any SavedPageLoading
    package var aperture: () -> CGRect? = { nil }
    private let reduceMotion: () -> Bool
    private let pagesEnabled: () -> Bool
    private let userIsActive: () -> Bool
    /// Exists before the window, so its overlay can be drawn off screen before the first page.
    private let transition = GenieTransition()

    package init(
        reduceMotion: @escaping () -> Bool = {
            NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        },
        pagesEnabled: @escaping () -> Bool = { AppPreferences.resultPagesEnabled() },
        userIsActive: @escaping () -> Bool = { UserActivity.isTypingElsewhere() },
        makeLoader: @escaping (TaskSnapshot) throws -> any SavedPageLoading
    ) {
        self.makeLoader = makeLoader
        self.reduceMotion = reduceMotion
        self.pagesEnabled = pagesEnabled
        self.userIsActive = userIsActive
    }

    /// Call once the App has launched: the opening and closing animations never show a gray frame,
    /// not even the first one.
    package func prepareTransitions() { transition.warmUp() }

    package func receive(_ message: CoreMessage) {
        switch message {
        case .snapshot(_, _, let tasks): currentTasks = Set(tasks.map(\.id))
        case .task(let task): currentTasks.insert(task.id)
        case .tasksCleared(let ids): currentTasks.subtract(ids)
        default: break
        }
        // Saved ratings reach pages already in the window for that revision.
        switch message {
        case .task(let task), .taskArchived(let task): resultWindow?.feedbackChanged(task)
        default: break
        }
        let tracked = tracker.receive(message)
        // With pages off the core's own completion and cue stand. The tracker still consumes these
        // results, so turning pages back on never opens pages for tasks that already finished.
        let results = pagesEnabled() ? tracked : []
        for task in results {
            lifecycle.begin(task, cleared: !currentTasks.contains(task.id))
        }
        if let visible = lifecycle.receive(message) { emit([visible]) }
        for task in results { show(task) }
        discardClosedHistory()
    }

    /// `byUser` is an open from the island or the tasks page; a new result is not.
    package func show(_ task: TaskSnapshot, byUser: Bool = false) {
        let task = lifecycle.original(task)
        guard pagesEnabled(), task.status == .done,
            task.resultMode == .generativeUI || task.resultMode == nil, task.resultText != nil
        else {
            return
        }
        if byUser { onOpenedByUser?() }
        let id = TaskResultID(task)
        let window = self.window
        if sessions[id] != nil {
            window.show(id, byUser: byUser)
            return
        }
        let session = ResultPageSession(task: task)
        sessions[id] = session
        session.onFinished = { [weak self] in
            self?.resultWindow?.loadingFinished(id)
            self?.discardClosedHistory()
        }
        window.add(session)
        window.show(id, byUser: byUser)
        let factory = makeLoader
        session.start { try factory(task) }
    }

    /// Every page shares one window, made when the first page is shown.
    private var window: ResultPageWindow {
        if let resultWindow { return resultWindow }
        let window = ResultPageWindow(
            aperture: { [weak self] in self?.aperture() }, reduceMotion: reduceMotion,
            userIsActive: userIsActive, transition: transition)
        window.onClose = { [weak self] in self?.discardClosedHistory() }
        window.onPresented = { [weak self] id in
            guard let self else { return }
            self.emit(self.lifecycle.finish(id, status: .done))
        }
        window.onFeedback = { [weak self] id, choice in
            guard let self, let task = self.sessions[id]?.task else { return }
            self.onFeedback?(task, choice)
        }
        // The text result is complete; the page shows later, or the island says it is ready.
        window.onHeldBack = { [weak self] id in
            guard let self else { return }
            self.emit(self.lifecycle.finish(id, status: .done))
        }
        window.onPageReady = { [weak self] id in
            guard let self, let task = self.sessions[id]?.task else { return }
            self.onPageReady?(task)
        }
        window.onPresentationFailed = { [weak self] id in
            guard let self, let task = self.sessions[id]?.task else { return }
            let messages = self.lifecycle.finish(id, status: .failed)
            if messages.isEmpty {
                // Opened by hand, so nothing is announced; the page is just no longer offered.
                self.lifecycle.markFailed(task)
                self.onPhasesChanged?(self.lifecycle.phases)
            }
            self.emit(messages)
        }
        resultWindow = window
        return window
    }

    private func emit(_ messages: [CoreMessage]) {
        for message in messages {
            if case .task(let task) = message, !currentTasks.contains(task.id) {
                onUpdate?(.taskArchived(task), lifecycle.phases)
            } else {
                onUpdate?(message, lifecycle.phases)
            }
        }
    }

    /// During the final App-owned step, cancellation belongs to the page session, not the core.
    package func cancel(_ taskID: String) -> Bool {
        guard let id = lifecycle.pending(taskID) else { return false }
        emit(lifecycle.finish(id, status: .cancelled))
        sessions[id]?.stop()
        resultWindow?.close(id, animated: false)
        return true
    }

    private func discardClosedHistory() {
        let expired = sessions.filter { id, session in
            !currentTasks.contains(id.taskID) && resultWindow?.isOpen(id) != true
                && !session.loading
        }.map(\.key)
        for id in expired {
            lifecycle.discard(id)
            resultWindow?.remove(id)
            sessions.removeValue(forKey: id)?.stop()
        }
    }

    package func stop() {
        for session in sessions.values { session.stop() }
        resultWindow?.closeAll(animated: false)
        for id in sessions.keys { resultWindow?.remove(id) }
        sessions.removeAll()
    }
}
