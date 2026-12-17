import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The fixed page header owns the session state, cancel and stop controls.
struct SkydiveLiveChatView: View {
    let session: SkydivePresentation

    var body: some View {
        if session.active && session.phase != .preparing {
            Group {
                if session.chat.entries.isEmpty {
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
                    Conversation(chat: session.chat)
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

    /// Boundaries depend only on immutable kinds. Streaming text invalidates a single message.
    private struct Block: Identifiable {
        let id: UUID
        let first: SkydiveLiveChat.Entry
        var steps: [SkydiveLiveChat.Entry] = []
    }

    private var blocks: [Block] {
        var result: [Block] = []
        for entry in entries {
            if entry.kind != .step || result.last?.first.kind != .step {
                result.append(Block(id: entry.id, first: entry))
            }
            if entry.kind == .step { result[result.count - 1].steps.append(entry) }
        }
        return result
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 18) {
            ForEach(blocks) { block in
                if block.steps.isEmpty {
                    ConversationMessage(entry: block.first)
                } else {
                    SkydiveConversationSteps(steps: block.steps)
                }
            }
        }
        .frame(maxWidth: 880, alignment: .leading)
        .padding(.horizontal, 8).padding(.vertical, 16)
        .frame(maxWidth: .infinity)
    }
}

private struct Conversation: View {
    let chat: SkydiveLiveChat
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var follow = SkydiveChatFollow()
    @State private var reading = false

    private struct Layout: Equatable {
        let height: CGFloat
        let atBottom: Bool
    }

    var body: some View {
        ScrollView { SkydiveConversationRows(entries: chat.entries) }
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
        } else if entry.kind == .notice {
            notice(entry.text, symbol: "stop.circle").font(.system(size: 13))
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

/// Each run of steps can be inspected independently, even while later replies stream.
struct SkydiveConversationSteps: View {
    let steps: [SkydiveLiveChat.Entry]
    @State private var expanded: Bool?
    @State private var diagnostics = Set<UUID>()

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
        return !activities.isEmpty && activities.allSatisfy { $0 == .observation }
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
        if let diagnostic = entry.diagnostic {
            let visible = diagnostics.contains(entry.id)
            Button {
                if visible { diagnostics.remove(entry.id) } else { diagnostics.insert(entry.id) }
            } label: {
                HStack(spacing: 7) {
                    stepTitle(entry)
                    Image(systemName: visible ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .medium)).accessibilityHidden(true)
                }.contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(visible ? L10n.text("已展开", "Expanded") : L10n.text("已折叠", "Collapsed"))
            .accessibilityIdentifier("skydive.chat.reason.\(entry.id)")
            if visible {
                Text(verbatim: diagnostic).fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled).padding(.leading, 22)
                    .accessibilityIdentifier("skydive.chat.diagnostic.\(entry.id)")
            }
        } else {
            stepTitle(entry)
        }
    }

    private func stepTitle(_ entry: SkydiveLiveChat.Entry) -> some View {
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

    private func icon(_ state: SkydiveLiveChat.Entry.State) -> some View {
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

    private func color(_ state: SkydiveLiveChat.Entry.State) -> Color {
        switch state {
        case .running: MainTheme.accent
        case .completed: MainTheme.done
        case .failed, .notExecuted: MainTheme.danger
        case .dispatched, .uncertain: MainTheme.running
        case .observed, .noResult, .cancelled: MainTheme.muted
        }
    }
}
