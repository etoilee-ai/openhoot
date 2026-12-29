import OpenHootClient
import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootInterface
import SwiftUI

extension ExecutorToolCall.Summary {
    var taskHistoryTitle: String {
        let detail = label.flatMap { $0.isEmpty ? nil : $0 }
        switch kind {
        case .mcp, .tool:
            return [connectorID ?? server ?? executor, tool, detail].compactMap { $0 }.joined(separator: " · ")
        case .command, .file, .search:
            return detail ?? tool
        }
    }
}

/// Calls of the same tool in a row that stand the same way, on one line: a task that renames thirty
/// files reads as one step.
struct TaskCallGroup: Identifiable, Equatable {
    private(set) var calls: [ExecutorToolCall.Summary]
    var first: ExecutorToolCall.Summary { calls[0] }
    /// Calls are only added at the end, so an open line stays open while the task runs.
    var id: String { first.id }

    static func groups(_ calls: [ExecutorToolCall.Summary]) -> [TaskCallGroup] {
        var groups: [TaskCallGroup] = []
        for call in calls {
            if let last = groups.last?.first, last.kind == call.kind, last.state == call.state,
                last.taskHistoryTitle == call.taskHistoryTitle
            {
                groups[groups.count - 1].calls.append(call)
            } else {
                groups.append(TaskCallGroup(calls: [call]))
            }
        }
        return groups
    }

    /// `Completed`, or `13 completed` for several.
    static func state(_ state: ExecutorToolCall.State, count: Int = 1, running: Bool) -> String {
        let several = count > 1
        return switch state {
        case .done: several ? L10n.text("\(count) 次完成", "\(count) completed") : L10n.text("完成", "Completed")
        case .failed: several ? L10n.text("\(count) 次失败", "\(count) failed") : L10n.text("失败", "Failed")
        case .started where running:
            several ? L10n.text("\(count) 次调用中", "\(count) running") : L10n.text("调用中", "Running")
        case .started, .unconfirmed:
            several
                ? L10n.text("\(count) 次未收到结果", "\(count) outcomes unconfirmed")
                : L10n.text("未收到结果", "Outcome unconfirmed")
        }
    }
}

struct TaskCallHistoryView: View {
    let task: TaskSnapshot
    let details: CaptureDetailStore
    /// Only this revision's calls, on the tasks page where each change is its own turn.
    var revision: Int? = nil
    @State private var calls: [ExecutorToolCall.Summary] = []
    @State private var expanded = false
    @State private var loaded = false
    @State private var unavailable = false
    @State private var retry = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !calls.isEmpty {
                TaskDisclosure(
                    title: L10n.text(
                        "执行过程 · \(calls.count) 次工具调用",
                        calls.count == 1 ? "Steps · 1 tool call" : "Steps · \(calls.count) tool calls"),
                    expanded: $expanded
                ) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(TaskCallGroup.groups(calls)) { group in
                            TaskCallGroupRow(
                                group: group, taskID: task.id, running: task.status == .running, details: details)
                        }
                    }
                }
            } else if loaded && !unavailable && details.hasEmptyExecutionLog(for: task.id) {
                TaskNote(L10n.text("此任务没有已记录的工具调用。", "No tool calls were recorded for this task."))
            }
            if unavailable {
                HStack(spacing: 10) {
                    TaskNote(L10n.text("暂时无法读取调用记录。", "Call history is unavailable."))
                    Button(L10n.text("重试", "Retry")) { retry += 1 }.buttonStyle(PageButtonStyle(small: true))
                }
            }
        }
        .task(
            id: "\(task.id)/\(task.revision ?? 1)/\(task.status.rawValue)/\(revision ?? 0)/\(retry)"
        ) {
            repeat {
                do {
                    let all = try await details.callSummaries(taskID: task.id)
                    let result =
                        revision.map { revision in all.filter { $0.revision == revision } } ?? all
                    try Task.checkCancellation()
                    if calls != result { calls = result }
                    unavailable = false
                } catch {
                    guard !Task.isCancelled else { return }
                    unavailable = true
                }
                loaded = true
                guard task.status == .running else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            } while !Task.isCancelled
        }
    }
}

/// One call, or several on one line that open to each of them.
private struct TaskCallGroupRow: View {
    let group: TaskCallGroup
    let taskID: String
    let running: Bool
    let details: CaptureDetailStore
    @State private var expanded = false

    var body: some View {
        if group.calls.count == 1 {
            TaskCallRow(
                call: group.first, title: group.first.taskHistoryTitle, taskID: taskID, running: running,
                details: details)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                TaskCallLine(
                    title: group.first.taskHistoryTitle, state: group.first.state, count: group.calls.count,
                    running: running, expanded: $expanded)
                if expanded {
                    ForEach(group.calls) { call in
                        TaskCallRow(
                            call: call, title: PageText.time(Date(timeIntervalSince1970: call.startedAt / 1000)),
                            taskID: taskID, running: running, details: details)
                    }
                    .padding(.leading, TaskDisclosureMark.indent)
                }
            }
        }
    }
}

private struct TaskCallLine: View {
    let title: String
    let state: ExecutorToolCall.State
    var count = 1
    let running: Bool
    @Binding var expanded: Bool
    @State private var hovering = false

    var body: some View {
        Button {
            expanded.toggle()
        } label: {
            HStack(spacing: 0) {
                TaskDisclosureMark(expanded: expanded, small: true)
                Text(title).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 10)
                Text(TaskCallGroup.state(state, count: count, running: running)).lineLimit(1).fixedSize()
                    .foregroundStyle(state == .failed ? MainTheme.danger : hovering ? MainTheme.text : MainTheme.muted)
            }
            .font(.system(size: 13)).monospacedDigit()
            .foregroundStyle(hovering ? MainTheme.text : MainTheme.muted)
            .frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }.help(title)
        .accessibilityValue(TaskDisclosureMark.value(expanded))
    }
}

private struct TaskCallRow: View {
    let call: ExecutorToolCall.Summary
    let title: String
    let taskID: String
    let running: Bool
    let details: CaptureDetailStore
    @State private var expanded = false
    @State private var detail: ExecutorToolCall?
    @State private var unavailable = false
    @State private var retry = 0

    private var icon: String {
        switch call.kind {
        case .mcp: "point.3.connected.trianglepath.dotted"
        case .command: "terminal"
        case .file: "doc.text"
        case .search: "magnifyingglass"
        case .tool: "wrench"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TaskCallLine(title: title, state: call.state, running: running, expanded: $expanded)
            if expanded { opened.padding(.leading, TaskDisclosureMark.indent).padding(.vertical, 6) }
        }
    }

    private var opened: some View {
        VStack(alignment: .leading, spacing: 8) {
            let source = [
                PageText.time(Date(timeIntervalSince1970: call.startedAt / 1000)), call.executor, call.tool,
                call.connectorID, call.server, "r\(call.revision)", call.elapsedMs.map { "\($0) ms" },
            ].compactMap { $0 }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: icon).accessibilityHidden(true)
                Text(source.joined(separator: " · ")).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .font(.system(size: 12)).foregroundStyle(MainTheme.muted)
            if let detail {
                content(L10n.text("输入", "Input"), detail.input)
                content(L10n.text("输出", "Output"), detail.output)
            }
            if unavailable {
                Button(L10n.text("重新读取详情", "Retry loading call details")) { retry += 1 }
                    .buttonStyle(PageButtonStyle(small: true))
            } else if detail == nil {
                ProgressView().controlSize(.small)
            }
        }
        .task(id: "\(call.id)/\(call.state.rawValue)/\(retry)") {
            do {
                let value = try await details.callDetail(taskID: taskID, callID: call.id)
                try Task.checkCancellation()
                detail = value
                unavailable = false
            } catch { if !Task.isCancelled { unavailable = true } }
        }
    }

    private func content(_ title: String, _ text: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.system(size: 12, weight: .semibold))
            if let text {
                ScrollView {
                    Text(verbatim: text).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220).fixedSize(horizontal: false, vertical: true)
            } else {
                TaskNote(L10n.text("执行器未报告。", "Not reported by the executor."))
            }
        }
    }
}
