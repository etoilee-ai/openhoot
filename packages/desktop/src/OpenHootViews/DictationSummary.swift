import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Home keeps lifetime totals above this separate, in-memory session view.
struct DictationSummary: View {
    let statistics: DictationStatistics

    var body: some View {
        DisclosureGroup {
            VStack(alignment: .leading, spacing: 12) {
                if statistics.count > 0 {
                    Divider()
                    Grid(alignment: .trailing, horizontalSpacing: 22, verticalSpacing: 8) {
                        statisticsRow(
                            L10n.text("已输入", "Inserted"), statistics.count(.inserted),
                            L10n.text("已复制", "Copied"), statistics.count(.copied))
                        statisticsRow(
                            L10n.text("粘贴未确认", "Paste unconfirmed"), statistics.count(.unconfirmed),
                            L10n.text("无文字", "No text"), statistics.count(.empty))
                        statisticsRow(
                            L10n.text("失败", "Failed"), statistics.failures,
                            L10n.text("已取消", "Cancelled"), statistics.count(.cancelled))
                    }
                    if statistics.recognition != nil || statistics.polish != nil {
                        Divider()
                        Grid(alignment: .trailing, horizontalSpacing: 18, verticalSpacing: 7) {
                            GridRow {
                                Text(L10n.text("处理耗时", "Processing")).gridColumnAlignment(.leading)
                                Text(L10n.text("次数", "Runs"))
                                Text(L10n.text("中位数", "Median"))
                                Text("P95").help(
                                    L10n.text("95% 的耗时不超过这个值", "95% of measured runs took this long or less."))
                            }.foregroundStyle(MainTheme.muted)
                            timing(L10n.text("识别", "Recognition"), statistics.recognition)
                            timing(L10n.text("润色", "Polish"), statistics.polish)
                        }
                    }
                    if statistics.polishFailures > 0 {
                        HStack {
                            Text(L10n.text("润色未完成，保留原文", "Original wording kept after incomplete polish"))
                                .foregroundStyle(MainTheme.muted)
                            Spacer()
                            Text(statistics.polishFailures.formatted())
                        }
                    }
                }
                Text(
                    L10n.text(
                        "仅统计本次运行最近 \(DictationStatistics.limit) 次语音输入，跳过敏感输入。成功输入或复制计为送达，取消不计入送达率。退出后清空本次统计。",
                        "Last \(DictationStatistics.limit) dictations this session, excluding sensitive input. Insertion or copying counts as delivery. Cancellations do not affect the rate. This summary clears when you quit."
                    )
                )
                .font(.system(size: 12)).foregroundStyle(MainTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
            .font(.system(size: 13)).monospacedDigit()
        } label: {
            HStack {
                Text(L10n.text("本次语音输入统计", "Dictation statistics")).font(.system(size: 14, weight: .semibold))
                Spacer()
                if statistics.attempts > 0 {
                    let counts = "\(statistics.delivered)/\(statistics.attempts)"
                    let rate = Double(statistics.delivered) / Double(statistics.attempts)
                    Text(L10n.text("已送达 \(counts)", "Delivered \(counts)")).foregroundStyle(MainTheme.muted)
                    Text(rate, format: .percent.precision(.fractionLength(0)))
                        .foregroundStyle(MainTheme.accent).fontWeight(.semibold)
                } else {
                    Text(L10n.text("暂无送达数据", "No delivery data")).foregroundStyle(MainTheme.muted)
                }
            }.font(.system(size: 13)).monospacedDigit()
        }
        .padding(16).mainCard()
    }

    @ViewBuilder
    private func timing(_ title: String, _ timing: DictationStatistics.Timing?) -> some View {
        if let timing {
            GridRow {
                Text(title).frame(maxWidth: .infinity, alignment: .leading)
                Text(timing.count.formatted())
                Text("\(timing.median) ms")
                Text("\(timing.p95) ms")
            }
        }
    }
}

func statisticsRow(_ title: String, _ count: Int, _ other: String, _ otherCount: Int) -> some View {
    GridRow {
        Text(title).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(MainTheme.muted)
        Text(count.formatted())
        Text(other).frame(maxWidth: .infinity, alignment: .leading).foregroundStyle(MainTheme.muted)
        Text(otherCount.formatted())
    }
}
