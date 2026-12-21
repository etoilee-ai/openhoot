import OpenHootContracts
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The fixed page header owns the session state, cancel and stop controls.
struct SkydiveLiveChatView: View {
    let session: SkydivePresentation

    var body: some View {
        if session.active && session.phase != .preparing {
            Group {
                if session.chat.entries.isEmpty && !session.isThinking && session.stage == nil {
                    VStack(spacing: 14) {
                        Image(systemName: "waveform").font(.system(size: 24, weight: .medium))
                            .foregroundStyle(MainTheme.accent)
                            .frame(width: 54, height: 54).background(MainTheme.accentSoft, in: Circle())
                            .accessibilityHidden(true)
                        Text(L10n.text("说出你想让电脑做的事。", "Say what you’d like your Mac to do."))
                            .foregroundStyle(MainTheme.muted)
                            .accessibilityIdentifier("skydive.chat.empty")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    Conversation(session: session)
                }
            }
            .font(.system(size: 14)).foregroundStyle(MainTheme.text)
        }
    }
}

/// Track user intent separately from content moving as a reply wraps onto another line.
struct SkydiveChatFollow {
    private(set) var following = true

    mutating func shouldScroll(atBottom: Bool, reading: Bool, heightChanged: Bool) -> Bool {
        if atBottom {
            following = true
        } else if reading {
            following = false
        }
        return following && !atBottom && heightChanged
    }
}

/// History shares the message and tool rows. Only the live view follows new speech.
struct SkydiveConversationRows: View {
    let entries: [SkydiveLiveChat.Entry]
    @State private var selectedTool: SkydiveLiveChat.Entry?

    /// Keep event order even if a new utterance arrives before the previous reply.
    private struct Block: Identifiable {
        let id: UUID
        let first: SkydiveLiveChat.Entry
        let earlierRequest: SkydiveLiveChat.Entry?
        var steps: [SkydiveLiveChat.Entry] = []
        var parallel: [SkydiveLiveChat.Entry] = []
        var isWork: Bool { !steps.isEmpty || !parallel.isEmpty }
    }

    private var blocks: [Block] {
        var result: [Block] = []
        var requests: [UUID: SkydiveLiveChat.Entry] = [:]
        var latestCommand: UUID?
        for entry in entries {
            let command = entry.commandID
            if entry.kind == .user {
                // A queued utterance has no owner until the helper acknowledges it.
                latestCommand = command
                if let command { requests[command] = entry }
            }
            // Interleaved observations share the command's space, never its step count or outcome.
            let work = entry.kind == .step || entry.kind == .parallel
            if !work || result.last?.isWork != true || result.last?.first.commandID != command {
                var earlierRequest: SkydiveLiveChat.Entry?
                if let command, command != latestCommand,
                    work || entry.kind == .reflection || entry.kind == .strategy
                        || (entry.kind == .assistant && entry.state != .noResult)
                {
                    earlierRequest = requests[command]
                }
                result.append(Block(id: entry.id, first: entry, earlierRequest: earlierRequest))
            }
            if entry.kind == .step { result[result.count - 1].steps.append(entry) }
            if entry.kind == .parallel { result[result.count - 1].parallel.append(entry) }
        }
        return result
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(blocks) { block in
                VStack(alignment: .leading, spacing: 4) {
                    if let request = block.earlierRequest {
                        Text(verbatim: L10n.text("先前指令「\(request.text)」", "Earlier request “\(request.text)”"))
                            .font(.caption).foregroundStyle(MainTheme.muted)
                            .lineLimit(1).truncationMode(.middle).help(request.text).textSelection(.enabled)
                            .accessibilityIdentifier("skydive.chat.source.\(block.id)")
                    }
                    if !block.isWork { ConversationMessage(entry: block.first) }
                    if block.first.kind == .parallel { SkydiveParallelWork(entries: block.parallel) }
                    if !block.steps.isEmpty {
                        SkydiveConversationSteps(steps: block.steps) { selectedTool = $0 }
                    }
                    if block.first.kind == .step && !block.parallel.isEmpty {
                        SkydiveParallelWork(entries: block.parallel)
                    }
                }
            }
        }
        .frame(maxWidth: 880, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        // A completed group can collapse while its live tool is still being inspected.
        .sheet(item: $selectedTool) { SkydiveToolDetails(entry: $0) }
    }
}

/// Keep running work in view even if newer observations have already finished.
struct SkydiveParallelWork: View {
    let entries: [SkydiveLiveChat.Entry]
    @State private var expanded = false

    var body: some View {
        let earlier = Set(entries.filter { $0.state != .running }.dropLast(2).map(\.id))
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(L10n.text("后台分析", "Background")).font(.caption.weight(.medium))
                .textSelection(.enabled).foregroundStyle(MainTheme.accent)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(MainTheme.accentSoft, in: RoundedRectangle(cornerRadius: 5)).fixedSize()
                .help(
                    L10n.text(
                        "工具名表示分析对象。实际操作单独列出。", "Tool names identify what was analyzed. Actions are listed separately."))
            VStack(alignment: .leading, spacing: 5) {
                ForEach(expanded ? entries : entries.filter { !earlier.contains($0.id) }) { entry in
                    if let detail = entry.detail, !detail.isEmpty {
                        let context =
                            SkydiveAction.isDesktopTool(detail)
                            ? L10n.text("相关工具 · \(detail)", "Related tool · \(detail)") : detail
                        let description = Text(verbatim: context).textSelection(.enabled).help(context)
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                stepTitle(entry)
                                description
                            }.fixedSize(horizontal: true, vertical: false)
                            VStack(alignment: .leading, spacing: 2) {
                                stepTitle(entry)
                                description.lineLimit(2).padding(.leading, 22)
                            }
                        }
                    } else {
                        stepTitle(entry)
                    }
                }
                if !earlier.isEmpty {
                    Button {
                        expanded.toggle()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                .font(.caption2).accessibilityHidden(true)
                            Text(
                                expanded
                                    ? L10n.text("收起", "Show less")
                                    : L10n.text("展开更早的 \(earlier.count) 项", "Show \(earlier.count) more"))
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("skydive.chat.parallel.more")
                }
            }
        }
        .font(.system(size: 12)).foregroundStyle(MainTheme.muted)
        .padding(.vertical, 3)
    }
}

private struct Conversation: View {
    let session: SkydivePresentation
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var follow = SkydiveChatFollow()
    @State private var reading = false

    private struct Layout: Equatable {
        let height: CGFloat
        let atBottom: Bool
    }

    var body: some View {
        ScrollView {
            SkydiveConversationRows(entries: session.chat.entries)
            LiveProgress(session: session)
        }
        .accessibilityLabel(L10n.text("实时对话", "Live chat"))
        .scrollBounceBehavior(.basedOnSize)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .scrollPosition($position)
        .onScrollPhaseChange { _, phase in
            reading = phase == .tracking || phase == .interacting || phase == .decelerating
        }
        // Only follow a change in line height. A reader looking back controls their own position.
        .onScrollGeometryChange(for: Layout.self) { geometry in
            Layout(
                height: geometry.contentSize.height,
                atBottom: geometry.visibleRect.maxY >= geometry.contentSize.height - 6)
        } action: { old, new in
            if follow.shouldScroll(
                atBottom: new.atBottom, reading: reading, heightChanged: new.height != old.height)
            {
                position.scrollTo(edge: .bottom)
            }
        }
        .overlay(alignment: .bottom) {
            if !follow.following {
                Button {
                    follow = SkydiveChatFollow()
                    position.scrollTo(edge: .bottom)
                } label: {
                    Label(L10n.text("回到最新", "Jump to latest"), systemImage: "arrow.down")
                }
                .buttonStyle(MainButtonStyle()).padding(.bottom, 10)
                .accessibilityIdentifier("skydive.chat.latest")
            }
        }
    }
}

/// Transient public captions only. Milestones already have their own row.
private struct LiveProgress: View {
    let session: SkydivePresentation

    var body: some View {
        if let summary = session.chatCaption {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(
                    session.isThinking ? L10n.text("思考中", "Thinking") : L10n.text("进行中", "In progress"),
                    systemImage: session.isThinking ? "ellipsis.bubble" : "scope"
                )
                .fixedSize().foregroundStyle(MainTheme.accent)
                Text(verbatim: summary).lineLimit(3).truncationMode(.head).textSelection(.enabled)
            }
            .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
            .frame(maxWidth: 880, alignment: .leading)
            .padding(.horizontal, 8).padding(.bottom, 16)
            .accessibilityIdentifier("skydive.chat.progress")
        }
    }
}

private struct ConversationMessage: View {
    let entry: SkydiveLiveChat.Entry

    var body: some View {
        if entry.kind == .user {
            HStack(spacing: 0) {
                Spacer(minLength: 48)
                VStack(alignment: .trailing, spacing: 4) {
                    if entry.state == .running {
                        Label(L10n.text("正在转写", "Transcribing"), systemImage: "waveform")
                            .font(.system(size: 11.5)).foregroundStyle(MainTheme.accent)
                    } else if let status = entry.status {
                        notice(status, symbol: "mic.slash").font(.system(size: 11.5))
                    }
                    message
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
                .background(
                    entry.state == .noResult ? MainTheme.soft : MainTheme.accentSoft,
                    in: RoundedRectangle(cornerRadius: 16))
            }
        } else if entry.kind == .strategy, let activity = entry.activity, let title = activity.stageLabel {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label(title, systemImage: activity.stageSymbol).fontWeight(.medium)
                    .foregroundStyle(MainTheme.accent).fixedSize()
                Text(verbatim: entry.text).foregroundStyle(MainTheme.text)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            .font(.system(size: 12.5))
            .accessibilityIdentifier("skydive.chat.stage.\(activity.rawValue)")
        } else if entry.kind == .reflection {
            SkydiveEvidenceCheck(entry: entry)
        } else if entry.kind == .notice {
            notice(entry.text, symbol: entry.state == .observed ? "waveform" : "stop.circle").font(.system(size: 13))
        } else if entry.state == .noResult {
            notice(entry.text, symbol: "mic.slash").font(.system(size: 13))
        } else {
            VStack(alignment: .leading, spacing: 6) {
                if entry.state == .running {
                    Label(L10n.text("正在回复", "Replying"), systemImage: "ellipsis.bubble")
                        .font(.system(size: 12)).foregroundStyle(MainTheme.muted)
                } else if let status = entry.status {
                    Text(verbatim: status).font(.system(size: 12)).foregroundStyle(MainTheme.muted)
                        .textSelection(.enabled)
                }
                message
            }
            .padding(.trailing, 24)
        }
    }

    private func notice(_ text: String, symbol: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).accessibilityHidden(true)
            Text(verbatim: text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        }
        .foregroundStyle(MainTheme.muted)
    }

    private var message: some View {
        Text(verbatim: entry.text).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)
    }
}

extension SkydiveLiveChat.Entry.Activity {
    var stageSymbol: String {
        switch self {
        case .waiting: "hourglass"
        case .ready: "play.circle"
        case .reassess: "arrow.triangle.branch"
        case .challenge: "bubble.left.and.bubble.right"
        default: "flag.fill"
        }
    }
}

/// A public question and finding, separate from the assistant's final answer.
struct SkydiveEvidenceCheck: View {
    let entry: SkydiveLiveChat.Entry
    var showEvidence = false
    @State private var expanded = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Label(
                    showEvidence
                        ? L10n.text("问题", "Question")
                        : entry.activity?.stageLabel ?? L10n.text("证据问答", "Evidence check"),
                    systemImage: entry.activity?.stageSymbol ?? "questionmark.bubble"
                )
                .foregroundStyle(MainTheme.accent)
                if let frame = entry.status { Text(verbatim: frame).monospacedDigit() }
                Spacer(minLength: 4)
                if !showEvidence, entry.outputSummary != nil {
                    Button {
                        expanded.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Text(L10n.text("依据", "Evidence"))
                            Image(systemName: expanded ? "chevron.up" : "chevron.down").font(.caption2)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("skydive.chat.evidence.\(entry.id)")
                }
            }
            .font(.caption.weight(.medium)).foregroundStyle(MainTheme.muted)
            Text(verbatim: entry.text).fontWeight(.medium)
            if let answer = entry.detail { Text(verbatim: answer).foregroundStyle(MainTheme.text) }
            if showEvidence || expanded, let evidence = entry.outputSummary {
                Divider().padding(.vertical, 2)
                Text(L10n.text("判断依据", "Supporting evidence")).font(.caption.weight(.medium))
                    .foregroundStyle(MainTheme.muted)
                Text(verbatim: evidence).font(.callout)
            }
        }
        .font(.system(size: 13)).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 13).padding(.vertical, 10)
        .background(MainTheme.stage, in: RoundedRectangle(cornerRadius: 10))
    }
}

/// Each run of steps can be inspected independently, even while later replies stream.
struct SkydiveConversationSteps: View {
    let steps: [SkydiveLiveChat.Entry]
    var inspect: (SkydiveLiveChat.Entry) -> Void = { _ in }
    @State private var expanded: Bool?

    var state: SkydiveLiveChat.Entry.State {
        if steps.contains(where: \.taskFailed) { return .failed }
        if steps.contains(where: { $0.state == .running }) { return .running }
        if steps.contains(where: { $0.state == .failed }) { return .failed }
        if steps.contains(where: { $0.state == .cancelled }) { return .cancelled }
        if steps.contains(where: { $0.state == .notExecuted }) { return .notExecuted }
        if steps.contains(where: { $0.state == .uncertain }) { return .uncertain }
        if steps.contains(where: { $0.state == .dispatched }) { return .dispatched }
        if steps.last(where: { $0.activity != nil })?.state == .noResult { return .noResult }
        if observedOnly { return .observed }
        return .completed
    }

    private var observedOnly: Bool {
        let activities = steps.compactMap(\.activity)
        return !activities.isEmpty && activities.allSatisfy { $0 == .observation || $0 == .frame }
    }

    func summary(_ state: SkydiveLiveChat.Entry.State) -> String {
        let count = L10n.text("\(steps.count) 个步骤", "\(steps.count) steps")
        let observation = L10n.text("仅查看，未操作", "Observed only")
        let dispatched = L10n.text("已下发，效果待核实", "Dispatched, effect unverified")
        let uncertain = L10n.text("送达情况未知", "Delivery unknown")
        var title =
            switch state {
            case .running: L10n.text("正在执行", "Working")
            case .failed:
                steps.contains(where: \.taskFailed)
                    ? L10n.text("任务未完成", "Task incomplete") : L10n.text("有步骤失败", "Some steps failed")
            case .cancelled: L10n.text("已中断", "Interrupted")
            case .notExecuted: L10n.text("有操作未执行", "Some actions didn’t run")
            case .uncertain: uncertain
            case .dispatched: dispatched
            case .observed: observation + " · " + count
            case .noResult: L10n.text("未找到可用结果", "No usable result")
            case .completed: count
            }
        if state == .completed && steps.contains(where: { $0.activity == .action }) {
            title += " · " + L10n.text("已执行操作", "Action taken")
        } else if state == .noResult && observedOnly {
            title += " · " + observation
        } else if state == .notExecuted || state == .failed {
            if steps.contains(where: { $0.state == .uncertain }) {
                title += " · " + uncertain
            } else if steps.contains(where: { $0.state == .dispatched }) {
                title += " · " + dispatched
            }
        }
        return title
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if let first = steps.first {
                if steps.count == 1 && !first.taskFailed {
                    step(first)
                } else {
                    let status = state
                    let visible =
                        expanded ?? [.running, .failed, .notExecuted, .uncertain, .cancelled].contains(status)
                    Button {
                        expanded = !visible
                    } label: {
                        HStack(spacing: 7) {
                            icon(status)
                            Text(verbatim: summary(status))
                            Image(systemName: visible ? "chevron.down" : "chevron.right")
                                .font(.system(size: 10, weight: .medium)).accessibilityHidden(true)
                        }
                        .padding(.vertical, 3).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityValue(visible ? L10n.text("已展开", "Expanded") : L10n.text("已折叠", "Collapsed"))
                    .accessibilityIdentifier("skydive.chat.steps.\(first.id)")
                    if visible {
                        VStack(alignment: .leading, spacing: 9) {
                            ForEach(steps) { entry in step(entry) }
                        }
                        .padding(.leading, 14)
                        .overlay(alignment: .leading) { Rectangle().fill(MainTheme.line).frame(width: 1) }
                        .padding(.leading, 7)
                    }
                }
            }
        }
        .font(.system(size: 12.5)).foregroundStyle(MainTheme.muted)
    }

    @ViewBuilder
    private func step(_ entry: SkydiveLiveChat.Entry) -> some View {
        if entry.arguments != nil || entry.diagnostic != nil || entry.outputPreview != nil || entry.outputSummary != nil
            || SkydiveAction.isDesktopTool(entry.text)
            || SkydiveCodexActivity.Tool(rawValue: entry.text) != nil
        {
            let hint = L10n.text("查看工具调用详情", "Show tool call details")
            HStack(spacing: 7) {
                stepTitle(entry)
                Image(systemName: "info.circle").accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay {
                Button {
                    inspect(entry)
                } label: {
                    Color.clear.contentShape(Rectangle())
                }
                .buttonStyle(.plain).help(hint)
                .accessibilityLabel(Text(verbatim: entry.text))
                .accessibilityHint(hint)
                .accessibilityIdentifier("skydive.chat.arguments.\(entry.id)")
            }
        } else {
            stepTitle(entry)
        }
    }
}

struct SkydiveToolDetails: View {
    let entry: SkydiveLiveChat.Entry
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                stepTitle(entry)
                Spacer()
                Button(L10n.text("完成", "Done")) { dismiss() }
                    .buttonStyle(MainButtonStyle()).keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 14)
            Divider()
            ScrollView {
                SkydiveToolReceipt(entry: entry)
                    .padding(20)
            }
        }
        .frame(width: 590, height: 490)
        .background(MainTheme.panel).foregroundStyle(MainTheme.text)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("skydive.chat.arguments.detail")
    }
}

struct SkydiveToolReceipt: View {
    let entry: SkydiveLiveChat.Entry

    private var missingOutput: String {
        switch entry.state {
        case .running: L10n.text("等待工具返回…", "Waiting for the tool…")
        case .cancelled: L10n.text("调用已中断，未收到结果。", "Interrupted before a result arrived.")
        default: L10n.text("这一步没有记录返回内容。", "No output was recorded for this step.")
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            let preview = entry.outputPreview
            let output = preview ?? entry.outputSummary
            if let diagnostic = entry.diagnostic, output != nil, diagnostic != output {
                HStack(alignment: .firstTextBaseline, spacing: 9) {
                    icon(entry.state)
                    Text(verbatim: diagnostic).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                }
                .frame(maxWidth: .infinity, alignment: .leading).padding(12)
                .foregroundStyle(color(entry.state))
                .background(color(entry.state).opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
            }
            SkydiveReceiptSection(
                title: preview == nil ? L10n.text("返回摘要", "Result summary") : L10n.text("返回内容", "Output preview"),
                value: output ?? entry.diagnostic, note: preview == nil ? nil : entry.outputSummary,
                placeholder: missingOutput, copyTitle: L10n.text("复制结果", "Copy output"), id: "output")
            SkydiveReceiptSection(
                title: L10n.text("调用参数", "Arguments"), value: entry.arguments,
                placeholder: L10n.text("这一步没有记录参数。", "No arguments were recorded for this step."),
                copyTitle: L10n.text("复制参数", "Copy arguments"), id: "arguments")
            if let points = entry.requestedScreenPoints {
                SkydiveReceiptSection(
                    title: L10n.text("请求点击的屏幕坐标", "Requested clicks in screen points"),
                    value: points, placeholder: "", copyTitle: L10n.text("复制坐标", "Copy coordinates"),
                    id: "screenPoints")
                Text(
                    L10n.text(
                        "带 frame_id 的 xy 是预览图像素。请求坐标不能证明点击已执行或命中。",
                        "With frame_id, xy uses image pixels. Requested points don’t confirm delivery or a hit."
                    )
                )
                .font(.caption).foregroundStyle(MainTheme.muted)
            }
        }
    }
}

@MainActor private func stepTitle(_ entry: SkydiveLiveChat.Entry) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 7) {
        icon(entry.state)
        Text(verbatim: entry.text).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
        Text(verbatim: entry.status ?? L10n.text("进行中", "Running"))
            .foregroundStyle(color(entry.state)).fontWeight(.medium).textSelection(.enabled)
        if let milliseconds = entry.milliseconds {
            Text("\(milliseconds) ms").monospacedDigit().font(.system(size: 11.5))
                .fixedSize().foregroundStyle(MainTheme.muted).textSelection(.enabled)
        }
    }
}

@MainActor private func icon(_ state: SkydiveLiveChat.Entry.State) -> some View {
    let symbol =
        switch state {
        case .running: "ellipsis.circle"
        case .completed: "checkmark.circle"
        case .observed: "eye"
        case .notExecuted: "nosign"
        case .dispatched: "paperplane"
        case .uncertain: "questionmark.circle"
        case .noResult: "magnifyingglass"
        case .failed: "exclamationmark.triangle"
        case .cancelled: "minus.circle"
        }
    return Image(systemName: symbol).font(.system(size: 12, weight: .medium))
        .foregroundStyle(color(state)).frame(width: 15).accessibilityHidden(true)
}

@MainActor private func color(_ state: SkydiveLiveChat.Entry.State) -> Color {
    switch state {
    case .running: MainTheme.accent
    case .completed: MainTheme.done
    case .failed, .notExecuted: MainTheme.danger
    case .dispatched, .uncertain: MainTheme.running
    case .observed, .noResult, .cancelled: MainTheme.muted
    }
}
