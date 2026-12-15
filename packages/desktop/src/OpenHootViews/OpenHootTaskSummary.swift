import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct OpenHootTaskSummary: View {
    let statistics: OpenHootTaskStatistics

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                if statistics.handled + statistics.noAction > 0 {
                    section(L10n.text("语音请求", "OpenHoot requests")) {
                        statisticsRow(
                            L10n.text("已处理", "Handled"), statistics.handled,
                            L10n.text("未触发操作", "No action"), statistics.noAction)
                    }
                }
                if statistics.tasks > 0 {
                    section(L10n.text("任务状态", "Task status")) {
                        statisticsRow(
                            L10n.text("已完成", "Completed"), statistics.done,
                            L10n.text("失败", "Failed"), statistics.failed)
                        statisticsRow(
                            L10n.text("执行中", "Running"), statistics.running,
                            L10n.text("已取消", "Cancelled"), statistics.cancelled)
                        statisticsRow(
                            L10n.text("等待回复", "Needs input"), statistics.needsReply,
                            L10n.text("等待中", "Waiting"), statistics.waiting)
                    }
                }
                if statistics.codex + statistics.claude > 0 {
                    section(L10n.text("已保留会话的任务", "Tasks with saved sessions")) {
                        statisticsRow("Codex", statistics.codex, "Claude Code", statistics.claude)
                    }
                }
                if statistics.approved + statistics.declined > 0 {
                    section(L10n.text("电脑操作确认", "Computer Use decisions")) {
                        statisticsRow(
                            L10n.text("已同意", "Approved"), statistics.approved,
                            L10n.text("已拒绝", "Declined"), statistics.declined)
                    }
                }
                Text(
                    L10n.text(
                        "本次运行中，请求、任务和操作确认各取最近 \(OpenHootTaskStatistics.limit) 条。一次请求可以直接回答，也可以产生多个任务。完成率只统计已完成和失败的任务。",
                        "Last \(OpenHootTaskStatistics.limit) requests, tasks and decisions each since launch. One request can yield a direct answer or several tasks. Only completed and failed tasks enter the completion rate."
                    )
                )
                .font(.system(size: 12)).foregroundStyle(MainTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            .font(.system(size: 13)).monospacedDigit()
        } label: {
            HStack {
                Text(L10n.text("本次语音助手统计", "Voice Assistant statistics"))
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                if statistics.resolved > 0 {
                    let rate = Double(statistics.done) / Double(statistics.resolved)
                    Text(L10n.text("完成率", "Completion")).foregroundStyle(MainTheme.muted)
                    Text(rate, format: .percent.precision(.fractionLength(0)))
                        .foregroundStyle(MainTheme.accent).fontWeight(.semibold)
                } else {
                    Text(L10n.text("暂无完成率", "No completion rate yet")).foregroundStyle(MainTheme.muted)
                }
            }.font(.system(size: 13)).monospacedDigit()
        }
        .padding(16).mainCard()
    }

    @ViewBuilder
    private func section<Rows: View>(_ title: String, @ViewBuilder rows: () -> Rows) -> some View {
        Divider()
        Text(title).fontWeight(.medium)
        Grid(alignment: .trailing, horizontalSpacing: 22, verticalSpacing: 8, content: rows)
    }
}
