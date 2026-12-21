import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct SkydiveAnalysisView: View {
    let record: SkydiveChatRecord
    var body: some View {
        TimelineReport(timeline: SkydiveTimeline(record), commands: SkydiveTimeline.commands(in: record))
            .frame(maxWidth: 1000)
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

    @State private var selected: UUID?
    @State private var zoom: CGFloat = 1
    @State private var jump: UUID?

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: 10) {
                metrics
                Divider()
                HStack {
                    Text(L10n.text("执行时间线", "Timeline")).font(.headline)
                    Spacer()
                    if timeline.span != nil {
                        Button {
                            zoom = max(zoom / 2, 0.0625)
                        } label: {
                            Image(systemName: "minus.magnifyingglass")
                        }
                        .disabled(zoom <= 0.0625)
                        Button {
                            zoom = 1
                        } label: {
                            Text(verbatim: "\(Int((zoom * 100).rounded()))%").monospacedDigit().frame(width: 48)
                        }.help(L10n.text("重置缩放", "Reset zoom"))
                        Button {
                            zoom = min(zoom * 2, 16)
                        } label: {
                            Image(systemName: "plus.magnifyingglass")
                        }
                        .disabled(zoom >= 16)
                    }
                }.buttonStyle(.plain)
                SkydiveTimelineChart(timeline: timeline, selected: selected, zoom: $zoom) { event in
                    if !events.contains(where: { $0.id == event.id }) { filter = .all }
                    selected = event.id
                    jump = event.id
                }
            }
            .padding(14)
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(MainTheme.line))
            .padding(.horizontal, 18).padding(.top, 12)
            HStack(spacing: 16) {
                tab(.all, L10n.text("事件", "Events"), timeline.events.count)
                tab(.strategy, L10n.text("策略", "Strategy"), timeline.strategies.count)
                tab(.attention, L10n.text("需关注", "Attention"), timeline.attention.count)
            }
            .padding(.horizontal, 20).padding(.top, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .bottom) { Divider() }
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if events.isEmpty {
                            Text(
                                filter == .strategy
                                    ? L10n.text(
                                        "没有记录策略更新或证据问答。", "No strategy updates or evidence checks were recorded.")
                                    : L10n.text("没有需要关注的事件。", "No events need attention.")
                            )
                            .foregroundStyle(MainTheme.muted).padding(20)
                        }
                        ForEach(events) { event in
                            TimelineRow(event: event, origin: timeline.origin) {
                                selected = event.id
                                inspected = event
                            }
                            .background(selected == event.id ? MainTheme.accent.opacity(0.10) : .clear)
                            .id(event.id)
                        }
                    }.padding(.bottom, 14)
                }
                .onChange(of: jump) { _, id in
                    guard let id else { return }
                    proxy.scrollTo(id, anchor: .center)
                    jump = nil
                }
            }
        }
        .sheet(item: $inspected) { event in
            TimelineDetail(
                event: event, command: commands.first { $0.id == event.row.commandID }?.title,
                goal: timeline.precedingStrategy(for: event), frame: timeline.evidenceFrame(for: event))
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
            if timeline.visionCalls == 0 && timeline.withImages > 0 {
                metric(L10n.text("请求附图", "With images"), "\(timeline.withImages) / \(timeline.requestCount)")
                    .help(L10n.text("旧版主模型收到新图片的请求数 / 总请求数。", "Earlier model requests with new images / all requests."))
            } else {
                metric(
                    L10n.text("视觉调用", "Vision calls"),
                    timeline.visionCalls > 0 || timeline.requestCount > 0 ? String(timeline.visionCalls) : nil
                )
                .help(
                    L10n.text(
                        "按视觉观察的回执计数，包含失败。单独截图不计入。",
                        "Counts recorded visual checks, including failures. Captures alone are excluded."))
            }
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
        let check = event.source == .reflection
        let emphasis = strategy || check
        let icon =
            event.stage?.stageSymbol ?? (strategy ? "flag.fill" : (check ? "questionmark.bubble" : event.lane.symbol))
        let background: Color = hovering ? MainTheme.hover : (emphasis ? MainTheme.stage : .clear)
        let time = event.start.map { SkydiveTimeline.time($0 - (origin ?? 0)) }
        Button(action: inspect) {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Text(verbatim: time ?? "—").font(.caption.monospacedDigit()).foregroundStyle(MainTheme.muted)
                    .frame(width: 55, alignment: .trailing).lineLimit(1).minimumScaleFactor(0.75)
                Image(systemName: icon)
                    .foregroundStyle(event.lane.tint).frame(width: 15).accessibilityLabel(event.label)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: row.text).lineLimit(strategy ? 3 : 2)
                        .fontWeight(emphasis ? .semibold : .medium)
                        .foregroundStyle(strategy ? MainTheme.accent : MainTheme.text)
                    if let status = event.summary(includeSource: true) {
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
            .background(background, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .padding(.horizontal, 10).padding(.vertical, 1)
        .accessibilityIdentifier("skydive.history.event.\(row.id)")
    }
}

extension SkydiveTimeline.Event {
    fileprivate var stage: SkydiveLiveChat.Entry.Activity? {
        guard row.kind == "strategy" || source == .reflection else { return nil }
        return row.activity.flatMap(SkydiveLiveChat.Entry.Activity.init(rawValue:))
    }

    var label: String {
        if row.kind == "strategy" { return stage?.stageLabel ?? L10n.text("策略更新", "Strategy update") }
        return sourceLabel ?? lane.title
    }

    fileprivate var sourceLabel: String? {
        if let label = stage?.stageLabel { return label }
        return switch source {
        case .reflection: L10n.text("证据问答", "Evidence check")
        case .image: L10n.text("工作区画面", "Workspace image")
        case .visualCheck: L10n.text("视觉问答", "Visual check")
        case .controlRead: L10n.text("读取控件", "Control read")
        case .pageRead: L10n.text("读取网页节点", "Page element read")
        case .workspaceRead: L10n.text("读取环境信息", "Workspace read")
        case .search: L10n.text("联网搜索", "Web search")
        case .input: L10n.text("键鼠输入", "Keyboard or pointer")
        case .appAction: L10n.text("应用与窗口操作", "App or window action")
        case .controlAction: L10n.text("程序化操作", "Programmatic action")
        case .shell: L10n.text("Shell 命令", "Shell command")
        case .export: L10n.text("导出文件", "File export")
        case .reply: L10n.text("回复", "Reply")
        case .background: L10n.text("后台辅助", "Background check")
        case .pageInput: L10n.text("网页节点定位 · 键鼠", "Page target · Input")
        case .accessibilityInput: L10n.text("辅助功能定位 · 键鼠", "Accessibility target · Input")
        case .frameInput: L10n.text("画面定位 · 键鼠", "Image target · Input")
        case .batch: L10n.text("批量操作", "Batch")
        case .plan: L10n.text("条件检查与操作", "Checks and input")
        case .continuous: L10n.text("连续控制", "Continuous input")
        default: nil
        }
    }

    fileprivate var statusColor: Color {
        if row.state == "failed" || row.state == "notExecuted" { return MainTheme.danger }
        if needsAttention || row.state == "dispatched" { return MainTheme.running }
        return MainTheme.muted
    }

    fileprivate func summary(includeSource: Bool = false) -> String? {
        let incomplete = row.taskFailed ? L10n.text("任务未完成", "Task incomplete") : nil
        let output = row.kind == "decision" ? row.outputSummary?.replacingOccurrences(of: "\n", with: ", ") : nil
        let detail =
            source == .background && row.detail?.hasPrefix("desktop_") == true
            ? row.detail.map { L10n.text("相关工具 · \($0)", "Related tool · \($0)") } : row.detail
        let details = [includeSource ? sourceLabel : nil, incomplete, row.status, detail, output].compactMap { $0 }
        return details.isEmpty ? nil : details.joined(separator: " · ")
    }
}

private struct TimelineDetail: View {
    let event: SkydiveTimeline.Event
    let command: String?
    let goal: String?
    let frame: SkydiveChatRecord.Row?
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
                    if event.source == .reflection {
                        SkydiveEvidenceCheck(entry: .init(record: row), showEvidence: true)
                    } else {
                        Text(verbatim: row.text).font(.headline)
                        if let summary = event.summary() {
                            Text(verbatim: summary).foregroundStyle(event.statusColor)
                        }
                    }
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                        if let source = frame?.status { field(L10n.text("画面来源", "Frame source"), source) }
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
                            || row.requestedScreenPoints != nil || event.lane == .hand || event.lane == .eye
                    {
                        Divider()
                        SkydiveToolReceipt(entry: SkydiveLiveChat.Entry(record: row))
                    }
                }
                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(20)
            }
        }
        .frame(width: 590, height: 490)
        .background(MainTheme.panel).foregroundStyle(MainTheme.text)
    }

    private func field(_ title: String, _ value: String) -> some View {
        GridRow(alignment: .firstTextBaseline) {
            Text(verbatim: title).foregroundStyle(MainTheme.muted).fixedSize()
            Text(verbatim: value).monospacedDigit()
        }
    }
}
