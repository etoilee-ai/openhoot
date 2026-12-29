import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Where the person answers a task's question: typed, or spoken into the microphone in the same
/// field. On the tasks page it stays under the scrolling conversation; a card holds a lower one.
struct TaskReplyField: View {
    let task: TaskSnapshot
    let model: ActivityOverlayModel
    var compact = false
    @FocusState private var focused: Bool
    @Environment(\.replyMeter) private var meter

    private var question: TaskQuestionReference? { task.questionReference }
    /// Kept by the model: leaving the page and coming back must not lose what was typed.
    private var draft: String { model.replyDraft(for: question) }
    private var draftBinding: Binding<String> {
        Binding(get: { draft }, set: { model.setReplyDraft($0, for: question) })
    }
    private var voice: ReplyListening { model.listening(to: question) }
    private var side: CGFloat { compact ? 30 : 36 }
    private var inset: CGFloat { compact ? 6 : 9 }

    /// The words of a spoken answer take the place of typed ones.
    private var spoken: (text: String, tentative: String)? {
        guard draft.isEmpty else { return nil }
        return switch voice {
        case .hearing(let text, let tentative): (text, tentative)
        case .judging(let heard), .heard(let heard): (heard, "")
        default: nil
        }
    }
    private var microphoneOn: Bool {
        switch voice {
        case .preparing, .listening, .transcribing, .hearing: true
        default: false
        }
    }
    private var delivered: Bool {
        switch voice {
        case .judging, .heard: true
        default: false
        }
    }
    private var answer: String { spoken.map { $0.text + $0.tentative } ?? draft }
    private var sendable: Bool {
        model.connected && !delivered && ActivityOverlayModel.reply(to: task, answer: answer) != nil
    }

    private var prompt: String {
        switch voice {
        case .preparing: L10n.text("正在准备麦克风…", "Getting the microphone ready…")
        case .listening: L10n.text("正在听，直接说就行", "Listening. Go ahead and speak.")
        case .transcribing: L10n.text("正在识别…", "Transcribing…")
        case .off where model.cannotListen(to: question):
            L10n.text("现在没法听你说，请输入回答", "Can’t listen right now. Type your answer.")
        default: L10n.text("输入回答，或点麦克风直接说", "Type an answer, or use the microphone")
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 6) {
            HStack(spacing: 10) {
                if microphoneOn, let meter { ReplyLevelBars(meter: meter) }
                words
            }
            .frame(minHeight: side)
            microphone
            send
        }
        .padding(.leading, compact ? 14 : 18).padding(.trailing, inset).padding(.vertical, inset)
        .background(MainTheme.panel, in: shape)
        .overlay(shape.strokeBorder(focused ? MainTheme.muted : MainTheme.strongLine))
        .contentShape(shape)
        .onTapGesture { focused = true }
        // Typing takes over: words overheard meanwhile must not answer first.
        .onChange(of: draft) { _, draft in
            if !draft.isEmpty, microphoneOn { model.stopListening(to: question) }
        }
        // A microphone the island opened keeps listening there.
        .onDisappear { if question == model.voiceQuestion { model.stopListening(to: question) } }
    }

    private var shape: RoundedRectangle {
        RoundedRectangle(cornerRadius: compact ? 14 : 18, style: .continuous)
    }

    private var words: some View {
        ZStack(alignment: .leading) {
            TextField(text: draftBinding, prompt: Text(prompt).foregroundStyle(MainTheme.muted), axis: .vertical) {
                Text(L10n.text("你的回答", "Your answer"))
            }
            .textFieldStyle(.plain).lineLimit(1...5).focused($focused)
            .onSubmit(submit)
            .opacity(spoken == nil ? 1 : 0)
            .accessibilityHidden(spoken != nil)
            if let spoken {
                (Text(verbatim: spoken.text).foregroundStyle(MainTheme.text)
                    + Text(verbatim: spoken.tentative).foregroundStyle(MainTheme.muted))
                    .lineLimit(3).truncationMode(.head)
            }
        }
        .font(.system(size: 14))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var microphone: some View {
        Button {
            guard let question else { return }
            if microphoneOn { model.stopListening(to: question) } else { model.listen(to: question) }
        } label: {
            Image(systemName: "mic").font(.system(size: compact ? 13 : 15, weight: .medium))
                .foregroundStyle(microphoneOn ? MainTheme.accent : MainTheme.muted)
                .frame(width: side, height: side)
                .background(microphoneOn ? MainTheme.accentSoft : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(!model.connected || delivered || voice == .paused)
        .help(microphoneLabel).accessibilityLabel(microphoneLabel)
    }

    private var microphoneLabel: String {
        microphoneOn
            ? L10n.text("停止听", "Stop listening") : L10n.text("用语音回答", "Answer by voice")
    }

    private var send: some View {
        Button(action: submit) {
            Image(systemName: "arrow.up").font(.system(size: compact ? 13 : 15, weight: .semibold))
                .foregroundStyle(sendable ? MainTheme.panel : MainTheme.muted)
                .frame(width: side, height: side)
                .background(sendable ? MainTheme.primaryButton : MainTheme.active, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain).disabled(!sendable)
        .help(L10n.text("发送", "Send")).accessibilityLabel(L10n.text("发送回答", "Send answer"))
    }

    private func submit() {
        guard sendable else { return }
        let answer = answer
        // The same words must not arrive a second time as a spoken reply.
        model.stopListening(to: question)
        model.reply(task, answer: answer)
    }
}

/// Four bars that follow the microphone while it hears an answer.
private struct ReplyLevelBars: View {
    let meter: LevelMeter
    @ReduceMotion private var reduceMotion
    private static let shares: [CGFloat] = [0.5, 1, 0.7, 0.4]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: reduceMotion)) { _ in
            let level = reduceMotion ? 0.5 : min(1, CGFloat(meter.level).squareRoot() * 2)
            HStack(spacing: 3) {
                ForEach(Self.shares.indices, id: \.self) { index in
                    Capsule().fill(MainTheme.accent)
                        .frame(width: 3, height: 5 + 13 * level * Self.shares[index])
                }
            }
            .frame(height: 18)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.1), value: level)
        }
        .accessibilityHidden(true)
    }
}
