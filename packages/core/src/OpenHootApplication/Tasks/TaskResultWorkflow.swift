import OpenHootContracts
import OpenHootDomain
import OpenHootPorts

/// Persist the completed text result before publishing the completion cue.
@MainActor
final class TaskResultWorkflow {
    private let ledger: TaskLedger
    private let repository: any TaskRepository
    private let publish: (CoreMessage) -> Void
    private let errorChanged: () -> Void
    private(set) var error: CoreProblem?

    init(
        ledger: TaskLedger, repository: any TaskRepository, publish: @escaping (CoreMessage) -> Void,
        errorChanged: @escaping () -> Void = {}
    ) {
        self.ledger = ledger
        self.repository = repository
        self.publish = publish
        self.errorChanged = errorChanged
    }

    func submit(_ task: TaskRecord) {
        guard var current = ledger.resultTask(task.id), current.revision == task.revision,
            current.status == "done", current.resultMode == .pending
        else { return }
        let previousError = error
        current.resultPageInput = nil
        current.resultMode = .text
        do {
            try repository.save(current)
            error = nil
        } catch {
            current.resultMode = .failed
            current.resultProblem = CoreProblem(
                "result.decision_unsaved", text: "结果展示决定未能保存，原始结果已保留。")
            current.resultError = current.resultProblem?.legacyText
            self.error = CoreProblem(
                "storage.result_decision_unsaved", text: "结果展示决定尚未保存，未开始展示，请检查本机存储。")
        }
        if previousError != error { errorChanged() }
        ledger.present(current)
        publish(.cue(error == nil ? .done : .failed, taskId: current.id))
    }
}
