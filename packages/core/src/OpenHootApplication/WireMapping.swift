import OpenHootContracts
import OpenHootDomain
import OpenHootPorts

/// Internal domain state and the stable host protocol evolve independently.
enum WireMapping {
    static func page(_ value: ResultPageRecord) -> ResultPage {
        var page = ResultPage(
            taskID: value.taskID, revision: value.revision, attempt: value.attempt,
            status: .init(rawValue: value.status.rawValue)!, html: value.html, error: value.error)
        page.previousAttempts = value.previousAttempts
        page.storageError = value.storageError
        page.problem = value.error == nil ? nil : value.problem
        page.storageProblem = value.storageError == nil ? nil : value.storageProblem
        return page
    }

    /// Explain an unfinished last turn in the App's copy only. The saved revision stays intact.
    static func history(_ record: TaskRecord, savedQuote: (TaskSource) -> String? = { _ in nil }) -> TaskSnapshot {
        var snapshot = task(record, savedQuote: savedQuote)
        switch record.status {
        case "running":
            snapshot.progress = nil
            snapshot.progressProblem = nil
            snapshot.clarificationAnswer = nil
            snapshot.spokenFollowUp = nil
            if record.cleanup == true {
                let external = record.external ?? ""
                snapshot.status = .cancelled
                snapshot.summaryProblem = CoreProblem(
                    "task.cleanup_interrupted", ["external": external],
                    text: "已取消；撤销外部安排时核心退出，请手动检查：\(external)")
            } else {
                snapshot.status = .failed
                snapshot.summaryProblem = CoreProblem(
                    "task.interrupted", text: "任务做到一半时 OpenHoot 退出了，请先确认已完成的操作再继续。")
            }
            snapshot.summary = snapshot.summaryProblem?.legacyText
        case TaskRecord.waiting, TaskRecord.asking:
            snapshot.status = .cancelled
            snapshot.ask = nil
            snapshot.wait = nil
            // Restoring history never asks the agent to undo work in another service.
            if let external = record.external ?? record.wait?.external, !external.isEmpty {
                snapshot.summaryProblem = CoreProblem(
                    "task.external_may_be_active", ["external": external],
                    text: "请手动检查「\(external)」。本地任务已取消，这项外部安排可能仍然有效。")
                snapshot.summary = snapshot.summaryProblem?.legacyText
            }
        case TaskRecord.legacyAwaitingApproval:
            snapshot.summaryProblem = CoreProblem(
                "task.recovered_not_dispatched", text: "补录不再派发任务，这条断网期间的历史指令没有执行。")
            snapshot.summary = snapshot.summaryProblem?.legacyText
        case TaskRecord.proposed:
            snapshot.status = .cancelled
            snapshot.summaryProblem = CoreProblem(
                "task.proposal_lapsed", text: "没有等到确认，这条任务没有执行。")
            snapshot.summary = snapshot.summaryProblem?.legacyText
        default: break
        }
        if snapshot.resultMode == .pending {
            snapshot.resultMode = .failed
            snapshot.resultProblem = CoreProblem(
                "result.routing_interrupted", text: "结果整理因核心退出而中断，原始结果已保留。")
            snapshot.resultError = snapshot.resultProblem?.legacyText
        }
        return snapshot
    }

    static func task(_ task: TaskRecord, savedQuote: (TaskSource) -> String? = { _ in nil }) -> TaskSnapshot {
        var snapshot = TaskSnapshot(
            id: task.id, seq: task.seq, origin: .init(rawValue: task.origin)!,
            kind: .init(rawValue: task.kind)!, title: task.title, dispatchText: task.dispatchText,
            status: .init(rawValue: task.status) ?? .cancelled, progress: task.progress,
            summary: task.summary,
            detail: task.detail, startedAt: task.startedAt, finishedAt: task.finishedAt,
            revision: task.revision,
            resultMode: task.resultMode.flatMap { .init(rawValue: $0.rawValue) },
            resultError: task.resultError,
            sources: task.sources.map {
                .init(
                    meetingID: $0.meetingID, quote: $0.quote ?? savedQuote($0), sentences: $0.sentences, at: $0.at,
                    revision: $0.revision)
            },
            feedback: task.feedback.map {
                TaskFeedbackChoice(
                    rating: .init(rawValue: $0.rating.rawValue)!,
                    reason: $0.reason.flatMap { .init(rawValue: $0.rawValue) })
            })
        if let remote = task.remote {
            // The saved result is evidence. An old phase cannot describe a machine's current state.
            snapshot.remote = TaskRemoteSnapshot(
                deviceId: remote.deviceId, deviceName: "", phase: nil, attemptId: remote.attemptId,
                late: remote.late.map(lateResult),
                dismissed: remote.dismissed)
        }
        snapshot.remoteConnectorCalls = task.remoteConnectorCalls
        snapshot.actionReceipts = task.actionReceipts
        snapshot.spokenResult = task.status == "done" ? task.spokenResult : nil
        if task.status == "running", let continuation = task.continuation {
            switch continuation.reason {
            case .reply: snapshot.clarificationAnswer = continuation.followUpText
            case .speech, .amend: snapshot.spokenFollowUp = continuation.followUpText
            default: break
            }
        }
        snapshot.summaryProblem = task.summary == nil ? nil : task.summaryProblem
        snapshot.resultProblem = task.resultError == nil ? nil : task.resultProblem
        snapshot.dispatchProblem = task.dispatchProblem
        snapshot.progressProblem = task.progress == nil ? nil : task.progressProblem
        if let wait = task.wait {
            snapshot.wait = TaskWaitSnapshot(
                note: wait.note, wakeAt: wait.wakeAt,
                listens: wait.listen ? true : nil, checkpointQuestion: wait.checkpointQuestion?.text
            )
        }
        if let ask = task.ask {
            snapshot.ask = TaskAskSnapshot(
                question: ask.question, options: ask.options, by: ask.by.rawValue, id: ask.id)
        }
        // A historical remote revision's conversation belongs to the device that ran it.
        if task.remote == nil, let session = task.session {
            snapshot.session = TaskSessionSnapshot(executor: session.executor, id: session.id)
        }
        return snapshot
    }

    /// `endedBy` says how a revision still saved as running ended, when the caller could tell.
    static func revision(_ task: TaskRecord, endedBy: TaskRevisionResult.Ending? = nil)
        -> TaskRevisionResult
    {
        TaskRevisionResult(
            revision: task.revision,
            // Keep every known historical status, including proposed. Older approvals read as cancelled.
            status: TaskSnapshot.Status(rawValue: task.status) ?? .cancelled,
            summary: task.summary, detail: task.detail,
            resultMode: task.resultMode.flatMap { .init(rawValue: $0.rawValue) },
            finishedAt: task.finishedAt, endedBy: task.status == "running" ? endedBy : nil,
            late: task.remote?.late.map(lateResult))
    }

    private static func lateResult(_ result: TaskRemote.LateResult) -> TaskRemoteSnapshot.Late {
        .init(status: result.status, summary: result.summary, at: result.at)
    }

    /// How a revision saved as running ended, from the revision saved after it: a change adds a
    /// context or keeps the task running; a cancellation adds neither. Nil while nothing came after
    /// it, and when the run ended otherwise, such as a remote run nobody waits for any longer.
    static func ending(of task: TaskRecord, next: TaskRecord?) -> TaskRevisionResult.Ending? {
        guard let next else { return nil }
        if (next.contexts?.count ?? 0) > (task.contexts?.count ?? 0) || next.status == "running" {
            return .change
        }
        return next.status == "cancelled" ? .cancel : nil
    }

    static func executors(_ report: ExecutorReport) -> ExecutorsSnapshot {
        ExecutorsSnapshot(
            preferred: .init(rawValue: report.preferred.rawValue)!,
            executors: report.executors.map {
                .init(
                    id: .init(rawValue: $0.id.rawValue)!,
                    state: .init(rawValue: $0.state.rawValue)!,
                    step: $0.step.flatMap { .init(rawValue: $0.rawValue) }, path: $0.path,
                    saved: $0.saved, node: $0.node, version: $0.version, candidates: $0.candidates,
                    problem: $0.problem?.text, loginURL: $0.loginURL, acceptsCode: $0.acceptsCode,
                    activity: $0.activity?.text, percent: $0.percent, verifiedAt: $0.verifiedAt,
                    proxy: $0.proxy?.legacyText, problemCode: $0.problem?.problem,
                    activityCode: $0.activity?.problem, proxyCode: $0.proxy, taskModel: $0.taskModel)
            }, storageError: report.storageError?.text,
            storageProblem: report.storageError?.problem, hasExplicitPreference: report.hasExplicitPreference)
    }

    static func executor(_ id: ExecutorsSnapshot.ID) -> ExecutorID { .init(rawValue: id.rawValue)! }
}
