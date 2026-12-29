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
        VStack(alignment: .leading, spacing: 7) {
            if !calls.isEmpty {
                DisclosureGroup(isExpanded: $expanded) {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(calls) { call in
                            TaskCallRow(call: call, taskID: task.id, running: task.status == .running, details: details)
                        }
                    }.padding(.top, 5)
                } label: {
                    Text(
                        L10n.text(
                            "执行过程 · \(calls.count) 次工具调用",
                            calls.count == 1
                                ? "Steps · 1 tool call" : "Steps · \(calls.count) tool calls")
                    ).font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
                }
            } else if loaded && !unavailable && details.hasEmptyExecutionLog(for: task.id) {
                Text(L10n.text("此任务没有已记录的工具调用。", "No tool calls were recorded for this task."))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if unavailable {
                HStack {
                    Text(L10n.text("暂时无法读取调用记录。", "Call history is unavailable."))
                    Button(L10n.text("重试", "Retry")) { retry += 1 }
                }.font(.caption)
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

private struct TaskCallRow: View {
    let call: ExecutorToolCall.Summary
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

    private var state: String {
        switch call.state {
        case .done: L10n.text("完成", "Completed")
        case .failed: L10n.text("失败", "Failed")
        case .started where running: L10n.text("调用中", "Running")
        case .started, .unconfirmed: L10n.text("未收到结果", "Outcome unconfirmed")
        }
    }

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                let source = [
                    call.executor, call.tool, call.connectorID, call.server, "r\(call.revision)",
                    call.elapsedMs.map { "\($0) ms" },
                ].compactMap { $0 }
                HStack {
                    Text(Date(timeIntervalSince1970: call.startedAt / 1000), style: .time)
                    Text(source.joined(separator: " · "))
                }.font(.caption).foregroundStyle(.secondary)
                if let detail {
                    content(L10n.text("输入", "Input"), detail.input)
                    content(L10n.text("输出", "Output"), detail.output)
                }
                if unavailable {
                    Button(L10n.text("重新读取详情", "Retry loading call details")) { retry += 1 }
                } else if detail == nil {
                    ProgressView().controlSize(.small)
                }
            }.padding(.vertical, 5)
                .task(id: "\(call.id)/\(call.state.rawValue)/\(retry)/\(expanded)") {
                    guard expanded else { return }
                    do {
                        let value = try await details.callDetail(taskID: taskID, callID: call.id)
                        try Task.checkCancellation()
                        detail = value
                        unavailable = false
                    } catch { if !Task.isCancelled { unavailable = true } }
                }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: icon).frame(width: 16)
                Text(call.taskHistoryTitle).lineLimit(1).truncationMode(.middle)
                    .help(call.taskHistoryTitle)
                Spacer(minLength: 4)
                Text(state).font(.caption).foregroundStyle(call.state == .failed ? Color.red : .secondary)
            }.font(.system(size: 12.5))
        }
    }

    private func content(_ title: String, _ text: String?) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold))
            if let text {
                ScrollView {
                    Text(verbatim: text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }.frame(maxHeight: 220)
            } else {
                Text(L10n.text("执行器未报告。", "Not reported by the executor.")).font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
