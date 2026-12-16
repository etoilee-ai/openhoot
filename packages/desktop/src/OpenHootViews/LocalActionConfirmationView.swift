import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

extension ConnectorActionQueue {
    /// Clarifications use the same single visible card as native reviews. Its only
    /// successful result is text. Even a choice named "Confirm" cannot approve a tool.
    package func ask(_ card: ReviewSpeechCard, connector: ConnectorID) async -> String? {
        guard card.kind == .question else { return nil }
        let outcome = await confirm(connector: connector) { [weak self] finish in
            let reply = Reply(card: card, decide: finish)
            let view = VoiceQuestionView(
                card: card, state: { [weak self] in self?.replyState ?? .unavailable },
                answer: { [weak self] in self?.answered },
                collapse: { [weak self] in self?.collapse() },
                cancel: { reply.click(approved: false) },
                choose: { text in finish(Answer(decision: .reply(text), heard: nil)) })
            return Content(height: NotchGeometry.sheet, view: AnyView(view), reply: reply)
        }
        guard case .reply(let text) = outcome else { return nil }
        return text
    }

    package func confirm(_ action: LocalActionReview, connector: ConnectorID) async -> LocalActionDecision? {
        await confirm(connector: connector) { [weak self] finish in
            let card = ReviewSpeechCard(kind: .confirmation, text: action.title + "\n" + action.detail)
            let reply = Reply(card: card, decide: finish)
            let view = LocalActionConfirmationView(
                action: action,
                voice: { [weak self] in self?.replyState ?? .unavailable },
                answered: { [weak self] in self?.answered },
                keyboardEnabled: { [weak self] in self?.keyboardEnabled == true },
                listenAgain: { [weak self] in self?.onListenAgain?() },
                collapse: { [weak self] in self?.collapse() },
                decide: reply.click)
            return Content(view: AnyView(view), reply: reply)
        }
    }
}

/// What OpenHoot Computer Use is about to do that cannot be taken back, asked on the island. Like a
/// task's question it is a card waiting for the person's reply: by voice, a click or the keyboard
/// (owner 2026-12-03/04). Answered, it says how for a moment before it closes. No title line: the
/// action itself comes first, the collapse button beside it (owner 2026-12-06).
struct LocalActionConfirmationView: View {
    let action: LocalActionReview
    let voice: () -> SpokenReplyState
    let answered: () -> ConnectorActionQueue.Answer?
    let keyboardEnabled: () -> Bool
    let listenAgain: () -> Void
    let collapse: () -> Void
    let decide: (Bool) -> Void

    var body: some View {
        let answered = answered()
        let cancel = L10n.text("取消这一步", "Cancel step")
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                ScrollView {
                    Text(verbatim: action.detail).font(.connectorBody).fixedSize(
                        horizontal: false, vertical: true
                    )
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 11)
                    .padding(.vertical, 9)
                }
                .accessibilityRepresentation {
                    Text(verbatim: action.detail)
                        .accessibilityIdentifier("task.confirmation.detail")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 10))
                CollapseButton(action: collapse)
            }
            HStack {
                Spacer(minLength: 0)
                if let answered, answered.confirmed == nil {
                    Text(L10n.text("已回复任务，未执行这一步", "Replied to task without taking this step"))
                        .font(.system(size: 12)).foregroundStyle(Palette.muted).frame(height: 26)
                } else {
                    TaskConfirmationActions(
                        confirm: action.confirmTitle, cancel: cancel,
                        keyboardEnabled: keyboardEnabled(), answered: answered?.confirmed,
                        onConfirm: { decide(true) }, onCancel: { decide(false) })
                }
            }
            .padding(.top, 11)
            ReplyStrip(
                state: ReplyListening(voice()),
                hint: L10n.text("可以确认、取消这一步，或直接补充说明", "Confirm, cancel this step, or say how to proceed"),
                answered: answered.map { answer in
                    ReplyAnswer(
                        heard: answer.heard,
                        choice: answer.confirmed.map { $0 ? action.confirmTitle : cancel })
                },
                again: listenAgain
            )
            .padding(.top, 12)
        }
        .foregroundStyle(Palette.text).preferredColorScheme(.dark)
        .padding(EdgeInsets(top: 6, leading: 20, bottom: 15, trailing: 20))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(action.title)
    }
}

/// Folds the card on show away; pointing at the island brings it back.
struct CollapseButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            StrokeIcon(glyph: .chevronUp)
                .frame(width: 26, height: 26)
                .background(Color.white.opacity(0.07), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(L10n.text("收起", "Collapse"))
        .accessibilityIdentifier("island.collapse")
    }
}

/// A question belongs to the current voice turn, with the familiar choices and
/// listening strip. A free-form answer can change the request at any time.
private struct VoiceQuestionView: View {
    let card: ReviewSpeechCard
    let state: () -> SpokenReplyState
    let answer: () -> ConnectorActionQueue.Answer?
    let collapse: () -> Void
    let cancel: () -> Void
    let choose: (String) -> Void

    var body: some View {
        let result = answer()
        let chosen: String? = {
            if case .reply(let text) = result?.decision { return text }
            return nil
        }()
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                let question = Text(verbatim: card.text)
                    .font(.system(size: 13, weight: .medium))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 5)
                ViewThatFits(in: .vertical) {
                    question
                    ScrollView(.vertical, showsIndicators: false) { question }
                }
                CollapseButton(action: collapse)
            }
            SheetView.answers(card.options, chosen: chosen.flatMap { card.options.firstIndex(of: $0) }, cancel: cancel)
            {
                choose(card.options[$0])
            }
            .disabled(result != nil)
            ReplyStrip(
                state: ReplyListening(state()),
                hint: L10n.text("直接说出你的回答", "Say your answer"),
                idle: L10n.text("恢复语音后可以直接回答", "Resume voice to answer aloud"),
                answered: result.map {
                    ReplyAnswer(heard: $0.heard, choice: chosen ?? L10n.text("已取消", "Cancelled"))
                }, again: {}
            )
            .padding(.top, 12)
        }
        .foregroundStyle(Palette.text).preferredColorScheme(.dark)
        .padding(EdgeInsets(top: 6, leading: 20, bottom: 15, trailing: 20))
        .accessibilityElement(children: .contain)
    }
}
