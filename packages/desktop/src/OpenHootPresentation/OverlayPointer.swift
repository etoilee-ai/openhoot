import AppKit
import Observation
import OpenHootContracts

/// Handles pointer movement and selection without taking focus from the current App.
extension ActivityOverlayModel {

    // MARK: Pointer

    package func pointer(inside: Bool) {
        if inside {
            leaveTimer?.cancel()
            leaveTimer = nil
            let entered = !pointerInside
            pointerInside = true
            // Hovering shows the whole sheet at once, not the one-line overview first. A toast with a
            // button keeps the island as it is, and a hint, a problem or the launch has its say first.
            if entered, connectorReviewFolded {
                onUnfoldConnectorReview?()
            } else if entered, toastAction == nil, hint == nil, problem == nil, launch == nil {
                openDetail()
            }
        } else if pointerInside, leaveTimer == nil, !menuOpen {
            // A menu opened from the island, such as "not useful" with its reasons, keeps it open.
            leaveTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.hoverLeaveGrace))
                guard !Task.isCancelled, let self else { return }
                self.leaveTimer = nil
                self.pointerInside = false
                // A question waits for its answer, and an answer on show has its moment.
                if self.questionOnShow == nil, self.questionCloseTimer == nil {
                    self.detailOpen = false
                }
            }
        }
    }

    /// Resting on the task line unfolds the sheet without a click. Only a pointer that moves onto the line
    /// counts: a line that appears or moves under a resting pointer, as when a toast drops or the sheet
    /// is collapsed, waits until the pointer has left it and come back.
    package func pointer(at point: CGPoint) {
        guard !confirmingConnectorAction else { return }
        let line = taskLineFrame
        let onLine = line?.contains(point) == true
        let arrived = lineHover.entered(line, at: point)
        if !onLine {
            hoverOpenTimer?.cancel()
            hoverOpenTimer = nil
        } else if arrived {
            hoverOpenTimer?.cancel()
            hoverOpenTimer = Task { [weak self] in
                try? await Task.sleep(for: .seconds(Self.hoverOpenDelay))
                guard !Task.isCancelled, let self else { return }
                self.hoverOpenTimer = nil
                self.openDetail()
            }
        }
    }

    package func click() {
        guard !confirmingConnectorAction else { return }
        if runsToastAction, let action = toastAction {
            showNext()
            action.run()
        } else if runsProblemAction {
            problemAction?.run()
        } else if opensMainWindow {
            onOpenMainWindow?()
        } else {
            if opensDetail, overviewTask != nil { onTaskDetailOpened?("island") }
            openDetail()
        }
    }

    private func openDetail() {
        guard opensDetail, let task = overviewTask else { return }
        pickDetail(task.id)
        detailPinned = false
        detailOpen = true
    }

    /// A click on a question's toast opens the sheet on that task, where it can be answered.
    func openDetail(on id: String) {
        guard pointerInside, islandTasks.contains(where: { $0.id == id }) else { return openDetail() }
        select(task: id)
        detailOpen = true
    }

    /// Picking the newest tab goes back to following tasks as they arrive.
    package func select(task id: String) {
        onTaskDetailOpened?("island")
        pickDetail(id)
        detailPinned = id != islandTasks.last?.id
    }

    /// The user chose what the sheet shows, so its buttons act at once.
    private func pickDetail(_ id: String) {
        detailSettleTimer?.cancel()
        detailSettleTimer = nil
        detailTaskID = id
        detailActionsReady = true
    }

    /// The person collapses the sheet. A question on show stays asked but no longer opens by itself;
    /// the ring and the sheet's tabs still show it.
    package func closeDetail() {
        detailOpen = false
        questionCloseTimer?.cancel()
        questionCloseTimer = nil
        answeredQuestion = nil
        guard let held = questionOnShow else { return }
        foldedQuestions.insert(held)
        questionOnShow = nil
        if told?.cue == .asking { showNext() }
    }

    /// A dismissed page may still be loading; reopening must not depend on its completion gate.
    /// A failed page is never offered again: the text result is the whole result.
    package func canShowResult(_ task: TaskSnapshot) -> Bool {
        guard resultPhases[task.id] != .failed else { return false }
        return
            (task.status == .done
            && (task.resultMode == .generativeUI || task.resultMode == nil)
            && task.resultText != nil)
            || resultPhases[task.id] == .running
    }

    package func cancel(task id: String) {
        onCancel?(id)
    }

    /// `record.removed`: the core deleted these records, here or through a tombstone.
    package func removeRecords(tasks ids: [String]) {
        let removed = Set(ids)
        openHootTaskActivity.remove(removed)
        tasks.removeAll { removed.contains($0.id) }
        archivedTasks.removeAll { removed.contains($0.id) }
    }
}

/// Distinguishes a pointer entering a task row from a row moving under a stationary pointer.
struct TaskLineHover {
    private var previousLine: CGRect?
    private var previousPoint: CGPoint?

    mutating func entered(_ line: CGRect?, at point: CGPoint) -> Bool {
        defer {
            previousLine = line
            previousPoint = point
        }
        guard let line, line == previousLine, let previousPoint else { return false }
        return line.contains(point) && !line.contains(previousPoint)
    }
}
