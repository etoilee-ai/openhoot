import OpenHootInterface
import OpenHootPresentation
import SwiftUI

struct MeetingSharing: View {
    let summaries: MeetingSummaries
    let colors: MeetingNoteColors

    var body: some View {
        if let agent = summaries.agent, !summaries.recording || agent == summaries.automaticAgent {
            let name = AgentSetup.name(agent)
            Text(
                L10n.text(
                    "停止后，\(name) 会用转写和「我的笔记」补全空标题，超过 5 分钟还会生成摘要。文字可能发往云端。",
                    "After you stop, \(name) uses the transcript and My thoughts to fill a blank title and summarize meetings over 5 minutes. It may send this text to the cloud."
                )
            )
            .font(.system(size: 12)).foregroundStyle(colors.muted).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            .accessibilityIdentifier("meeting-sharing")
        }
    }
}

struct MeetingSummary: View {
    @Bindable var session: MeetingSessionModel
    let colors: MeetingNoteColors
    @State private var copied = false

    var body: some View {
        if session.phase != .ended {
            if let agent = session.summaries.agent, session.summaries.automaticAgent == agent {
                Text(
                    L10n.text(
                        "超过 5 分钟的会议结束后会自动生成摘要。较短的会议可以在结束后手动生成。",
                        "Meetings over 5 minutes get a summary automatically after you stop. For shorter meetings, you can generate one then."
                    )
                )
                .foregroundStyle(colors.muted).lineSpacing(4)
                .accessibilityIdentifier("meeting-after-stop")
            } else if session.summaries.agent == nil {
                MeetingSummaryActions.unavailable.foregroundStyle(colors.muted)
                    .accessibilityIdentifier("meeting-summary-unavailable")
            } else {
                Text(L10n.text("录音结束后可以手动生成摘要。", "You can generate a summary after recording stops."))
                    .foregroundStyle(colors.muted)
            }
        } else {
            HStack(alignment: .top, spacing: 8) {
                MeetingSummaryActions(note: session.note, summaries: session.summaries, colors: colors) { confirmed in
                    session.summaries.generate(session, replaceEdits: confirmed)
                }
                Spacer(minLength: 0)
                if !session.summary.isEmpty {
                    let copy = L10n.text("复制摘要", "Copy Summary")
                    Button {
                        copied = CopyFeedback.copy(session.summary)
                    } label: {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .frame(width: 30, height: 30).contentShape(Rectangle())
                    }
                    .copyConfirmation($copied).help(copy).accessibilityLabel(copy)
                    .accessibilityIdentifier("meeting-copy-summary")
                }
            }
            .padding(.bottom, 14)
            if session.note.summary != nil {
                if session.summaries.pending(session.note.id) != nil {
                    ScrollView {
                        Text(session.summary).lineSpacing(5).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    TextEditor(text: $session.summary)
                        .scrollContentBackground(.hidden).lineSpacing(5)
                        .padding(.leading, -5).padding(.bottom, 12)
                        .accessibilityLabel(L10n.text("摘要", "Summary"))
                        .accessibilityIdentifier("meeting-summary-body")
                }
            }
        }
    }
}

struct MeetingSummaryActions: View {
    let note: MeetingNote
    let summaries: MeetingSummaries
    let colors: MeetingNoteColors
    let generate: (Bool) -> Void
    @State private var confirming = false

    static var unavailable: Text {
        Text(
            L10n.text(
                "暂时无法生成摘要。请在「设置 → AI 模型」中连接 AI 订阅，并在「任务执行」中选择已连接的助手。",
                "Summary generation is unavailable. In Settings → AI models, connect an AI subscription and select it under Agent tasks."
            )
        )
    }

    private var retry: Bool { summaries.failures[note.id] == .summary }
    private var existing: Bool { note.summary?.isEmpty == false }
    private var action: String {
        if retry { return L10n.text("重试", "Retry") }
        return existing ? L10n.text("重新生成", "Regenerate") : L10n.text("生成摘要", "Generate summary")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            if summaries.recording {
                Text(L10n.text("录音结束后可生成摘要。", "Generate a summary after recording stops."))
            } else if summaries.pending(note.id) != nil {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(
                        summaries.generatingSummary(note.id)
                            ? L10n.text("正在生成摘要…", "Generating summary…")
                            : L10n.text("正在生成标题…", "Generating title…"))
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("meeting-summary-progress")
            } else if let agent = summaries.agent {
                if !note.hasSourceText {
                    Text(L10n.text("没有最终转写。可以先写下你的想法。", "No final transcript. Add text in My thoughts first."))
                } else if !note.fitsGenerationLimit {
                    Text(L10n.text("笔记过长，无法生成摘要。", "This note is too long to summarize."))
                } else {
                    if retry {
                        Text(L10n.text("生成未完成，请重试。", "Generation didn’t finish. Try again."))
                    } else if summaries.failures[note.id] == .title, note.title.isEmpty {
                        Text(
                            L10n.text(
                                "标题生成失败。生成摘要时会再试一次。",
                                "No title was generated. Generating a summary will retry the title."))
                    }
                    Button {
                        if note.summaryEdited == true { confirming = true } else { generate(false) }
                    } label: {
                        Label(action, systemImage: retry || existing ? "arrow.clockwise" : "sparkle")
                            .font(.system(size: 13, weight: .semibold)).foregroundStyle(colors.ink)
                            .padding(.horizontal, 12).frame(height: 30)
                            .background(colors.line, in: RoundedRectangle(cornerRadius: 8))
                    }
                    .disabled(summaries.busy)
                    .accessibilityIdentifier(
                        retry ? "meeting-retry-summary" : existing ? "meeting-regenerate" : "meeting-generate"
                    )
                    .alert(L10n.text("替换编辑过的摘要？", "Replace your edited summary?"), isPresented: $confirming) {
                        Button(L10n.text("取消", "Cancel"), role: .cancel) {}
                        Button(L10n.text("替换", "Replace"), role: .destructive) { generate(true) }
                    } message: {
                        Text(
                            L10n.text(
                                "生成成功后，现有修改将被替换。", "A new summary will replace your edits if generation succeeds."))
                    }
                    let name = AgentSetup.name(agent)
                    Text(
                        L10n.text(
                            "\(name) 可能会将转写和「我的笔记」发往云端。",
                            "\(name) may send the transcript and My thoughts to the cloud."
                        )
                    ).font(.system(size: 12))
                }
            } else {
                Self.unavailable.accessibilityIdentifier("meeting-summary-unavailable")
            }
        }
        .foregroundStyle(colors.muted).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
    }
}
