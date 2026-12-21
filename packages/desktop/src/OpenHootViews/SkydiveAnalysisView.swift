import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct SkydiveAnalysisView: View {
    let record: SkydiveChatRecord
    @State private var command: UUID?

    var body: some View {
        let commands = SkydiveTimeline.commands(in: record)
        let selection = commands.first { $0.id == command }
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(L10n.text("执行时间线", "Timeline")).font(.headline)
                Spacer(minLength: 0)
                if !commands.isEmpty {
                    let all = L10n.text("全部指令 (\(commands.count))", "All commands (\(commands.count))")
                    Menu {
                        Button(all) { command = nil }
                        Divider()
                        ForEach(commands) { item in
                            Button(String(item.title.prefix(80))) { command = item.id }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Text(verbatim: selection?.title ?? all).lineLimit(1).truncationMode(.middle)
                            Image(systemName: "chevron.down").font(.caption2)
                        }
                        .foregroundStyle(MainTheme.accent)
                    }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("skydive.history.commands")
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            TimelineReport(timeline: SkydiveTimeline(record, command: command), commands: commands)
                .id(command)
        }
        .frame(maxWidth: 880)
        .frame(maxWidth: .infinity)
    }
}

private struct TimelineReport: View {
    enum Filter { case all, strategy, attention }
    let timeline: SkydiveTimeline
    let commands: [SkydiveTimeline.Command]
    @State private var filter = Filter.all
    @State private var inspected: SkydiveTimeline.Event?

    private var events: [SkydiveTimeline.Event] {
        switch filter {
        case .all: timeline.events
        case .strategy: timeline.strategies
        case .attention: timeline.attention
        }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                VStack(spacing: 12) {
                    metrics
                    Divider()
                    SkydiveTimelineChart(timeline: timeline) { inspected = $0 }
                    if let longest = timeline.longest, let duration = longest.duration {
                        Divider()
                        Button {
                            inspected = longest
                        } label: {
                            HStack {
                                Text(L10n.text("最长步骤", "Longest step")).foregroundStyle(MainTheme.muted)
                                Text(verbatim: longest.row.text).lineLimit(1).truncationMode(.middle)
                                Spacer(minLength: 0)
                                Text(verbatim: SkydiveTimeline.time(duration)).monospacedDigit().fontWeight(.medium)
                                Image(systemName: "chevron.right").foregroundStyle(MainTheme.muted).font(.caption2)
                            }
                            .font(.system(size: 12)).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(14)
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MainTheme.line))
                .padding(.horizontal, 18)
                Section {
                    if events.isEmpty {
                        Text(
                            filter == .strategy
                                ? L10n.text("没有记录公开的策略更新。", "No public strategy updates were recorded.")
                                : L10n.text("没有需要关注的事件。", "No events need attention.")
                        )
                        .foregroundStyle(MainTheme.muted).padding(20)
                    }
                    ForEach(events) { event in
                        TimelineRow(event: event, origin: timeline.origin) { inspected = event }
                    }
                } header: {
                    HStack(spacing: 16) {
                        tab(.all, L10n.text("事件", "Events"), timeline.events.count)
                        tab(.strategy, L10n.text("策略", "Strategy"), timeline.strategies.count)
                        tab(.attention, L10n.text("需关注", "Attention"), timeline.attention.count)
                    }
                    .padding(.horizontal, 20).padding(.top, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MainTheme.panel)
                    .overlay(alignment: .bottom) { Divider() }
                }
            }
            .padding(.bottom, 14)
        }
        .sheet(item: $inspected) { event in
            TimelineDetail(
                event: event, command: commands.first { $0.id == event.row.commandID }?.title,
                goal: timeline.precedingStrategy(for: event))
        }
    }

    private func tab(_ value: Filter, _ title: String, _ count: Int) -> some View {
        let selected = value == filter
        return Button {
            filter = value
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: title)
                Text(verbatim: "\(count)").monospacedDigit()
                    .foregroundStyle(value == .attention && count > 0 ? MainTheme.running : MainTheme.muted)
            }
            .font(.system(size: 12, weight: .medium)).foregroundStyle(selected ? MainTheme.accent : MainTheme.muted)
            .padding(.vertical, 12)
            .overlay(alignment: .bottom) {
                if selected { Capsule().fill(MainTheme.accent).frame(height: 2) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("skydive.history.filter.\(value)")
    }

    private var metrics: some View {
        HStack(spacing: 8) {
            metric(L10n.text("事件跨度", "Event span"), timeline.span.map(SkydiveTimeline.time))
                .help(L10n.text("首个事件到最后一个事件，含空闲时间。", "First to last event, including idle time."))
            Divider()
            let samples = timeline.firstActions
            metric(
                samples.count > 1 ? L10n.text("首操作中位数", "Median first action") : L10n.text("首次操作", "First action"),
                timeline.firstActionMedian.map(SkydiveTimeline.time)
            )
            .help(
                L10n.text(
                    "从指令接收到首次操作开始。仅统计有操作回执的指令，共 \(samples.count) 条。",
                    "From command acceptance to the start of the first action. Based on \(samples.count) commands with action receipts."
                ))
            Divider()
            metric(
                L10n.text("并行采用", "Parallel used"),
                timeline.parallelTotal == 0 ? nil : "\(timeline.parallelUsed) / \(timeline.parallelTotal)"
            )
            .help(L10n.text("主任务采用的结果数 / 全部并行任务数。", "Results used by the main task / all parallel tasks."))
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func metric(_ title: String, _ value: String?) -> some View {
        VStack(spacing: 4) {
            Text(verbatim: title).font(.caption).foregroundStyle(MainTheme.muted)
            Text(verbatim: value ?? "—").font(.system(size: 17, weight: .semibold)).monospacedDigit()
        }
        .lineLimit(1).minimumScaleFactor(0.8).frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}

private struct TimelineRow: View {
    let event: SkydiveTimeline.Event
    let origin: Int?
    let inspect: () -> Void
    @State private var hovering = false

    var body: some View {
        let row = event.row
        let strategy = row.kind == "strategy"
        let time = event.start.map { SkydiveTimeline.time($0 - (origin ?? 0)) }
        Button(action: inspect) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(verbatim: time ?? "—").font(.caption.monospacedDigit()).foregroundStyle(MainTheme.muted)
                    .frame(width: 55, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.75)
                Image(systemName: strategy ? "flag.fill" : event.lane.symbol)
                    .foregroundStyle(event.lane.tint).frame(width: 15).accessibilityLabel(event.label)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.text).lineLimit(strategy ? 3 : 2)
                        .fontWeight(strategy ? .semibold : .medium)
                        .foregroundStyle(strategy ? MainTheme.accent : MainTheme.text)
                    if let status = event.summary {
                        Text(verbatim: status).font(.system(size: 11.5)).foregroundStyle(event.statusColor).lineLimit(2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let duration = event.duration ?? row.milliseconds, duration > 0 {
                    Text(verbatim: SkydiveTimeline.time(duration)).font(.caption.monospacedDigit())
                        .foregroundStyle(MainTheme.muted).fixedSize()
                }
                Image(systemName: "chevron.right").font(.system(size: 10)).foregroundStyle(MainTheme.strongLine)
            }
            .font(.system(size: 12.5))
            .padding(.horizontal, 9).padding(.vertical, 9)
            .background(
                hovering ? MainTheme.hover : strategy ? MainTheme.stage : .clear, in: RoundedRectangle(cornerRadius: 8)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .padding(.horizontal, 10).padding(.vertical, 1)
        .accessibilityIdentifier("skydive.history.event.\(row.id)")
    }
}

extension SkydiveTimeline.Event {
    fileprivate var label: String { row.kind == "strategy" ? L10n.text("策略更新", "Strategy update") : lane.title }

    fileprivate var statusColor: Color {
        if row.state == "failed" || row.state == "notExecuted" { return MainTheme.danger }
        if needsAttention || row.state == "dispatched" { return MainTheme.running }
        return MainTheme.muted
    }

    fileprivate var summary: String? {
        let incomplete = row.taskFailed ? L10n.text("任务未完成", "Task incomplete") : nil
        let details = [incomplete, row.status, row.detail].compactMap { $0 }
        return details.isEmpty ? nil : details.joined(separator: " · ")
    }
}

private struct TimelineDetail: View {
    let event: SkydiveTimeline.Event
    let command: String?
    let goal: String?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let row = event.row
        VStack(spacing: 0) {
            HStack {
                Label(event.label, systemImage: event.lane.symbol).font(.headline).foregroundStyle(event.lane.tint)
                Spacer()
                Button(L10n.text("完成", "Done")) { dismiss() }.buttonStyle(MainButtonStyle()).keyboardShortcut(
                    .cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: row.text).font(.headline)
                    if let summary = event.summary {
                        Text(verbatim: summary).foregroundStyle(event.statusColor)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                        if let command, command != row.text { field(L10n.text("关联指令", "Command"), command) }
                        if let goal {
                            field(L10n.text("上一条策略", "Prior strategy"), goal)
                        }
                        if let start = event.start {
                            let range = event.end.map { $0 > start ? " – \($0) ms" : "" } ?? ""
                            field(L10n.text("从监听开始", "Since listening began"), "\(start) ms" + range)
                        }
                        if let offset = row.associatedOffsetMS {
                            field(L10n.text("指令接收", "Command accepted"), "\(offset) ms")
                        }
                        if let duration = row.milliseconds {
                            field(L10n.text("上报耗时", "Reported duration"), "\(duration) ms")
                        }
                    }
                    if row.kind == "step",
                        row.arguments != nil || row.outputSummary != nil || row.diagnostic != nil
                            || row.requestedScreenPoints != nil || event.lane == .tool || event.lane == .observation
                    {
                        Divider()
                        SkydiveToolReceipt(entry: SkydiveLiveChat.Entry(record: row))
                    }
                }
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
        }
        .frame(width: 540, height: 420)
        .background(MainTheme.panel).foregroundStyle(MainTheme.text)
    }

    private func field(_ title: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(verbatim: title).foregroundStyle(MainTheme.muted).fixedSize()
            Text(verbatim: value).monospacedDigit()
        }
    }
}
