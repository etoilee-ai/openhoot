import OpenHootContracts
import OpenHootDomain
import OpenHootPorts

/// Read saved HTML by task revision. Never resume an interrupted request or rewrite its record.
@MainActor
final class ResultPageWorkflow {
    private let repository: any ResultPageRepository
    /// Retained for diagnostics. Each lookup reports its own failure by throwing.
    private(set) var loadError: CoreProblem?
    private static let historyUnreadable = CoreProblem("storage.pages_unreadable", text: "结果页面历史无法读取，已有文件已保留。")

    init(repository: any ResultPageRepository) {
        self.repository = repository
        do { try repository.validate() } catch { loadError = Self.historyUnreadable }
    }

    func savedPage(for task: TaskRecord) throws -> ResultPageRecord? {
        guard task.status == "done", task.resultMode == .generativeUI || task.resultMode == nil else { return nil }
        do {
            guard var page = try repository.find(taskID: task.id, revision: task.revision) else { return nil }
            if page.status == .running {
                page.status = .failed
                page.report(CoreProblem("page.interrupted", text: "页面生成已中断，已保留原任务结果。"))
            }
            return page
        } catch {
            loadError = Self.historyUnreadable
            throw error
        }
    }
}
