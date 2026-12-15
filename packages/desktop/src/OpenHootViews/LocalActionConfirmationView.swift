import OpenHootConnectorContracts
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

extension ConnectorActionQueue {
    package func confirm(_ action: LocalActionReview, connector: ConnectorID) async -> Bool {
        await confirm(connector: connector) { [weak self] finish in
            let view = LocalActionConfirmationView(
                action: action,
                voice: { [weak self] in self?.replyState ?? .unavailable },
                answered: { [weak self] in self?.answered },
                keyboardEnabled: { [weak self] in self?.keyboardEnabled == true },
                listenAgain: { [weak self] in self?.onListenAgain?() },
                collapse: { [weak self] in self?.collapse() },
                decide: { [weak self] decision in
                    self?.answer(confirmed: decision == true) { finish(decision) }
                })
            // The model decides from the action what a spoken reply means (owner 2026-12-04).
            let card = ReviewSpeechCard(
                kind: .confirmation, text: action.title + "\n" + action.detail)
            return Content(
                view: AnyView(view),
                reply: Reply(card: card) { decision in
                    switch decision {
                    case .confirm: finish(true)
                    case .cancel: finish(nil)
                    case .option, .answer, .unclear, .unavailable: break
                    }
                })
        } ?? false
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
    let decide: (Bool?) -> Void

    var body: some View {
        let answered = answered()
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
                TaskConfirmationActions(
                    confirm: action.confirmTitle, cancel: L10n.text("取消", "Cancel"),
                    keyboardEnabled: keyboardEnabled(), answered: answered?.confirmed,
                    onConfirm: { decide(true) }, onCancel: { decide(nil) })
            }
            .padding(.top, 11)
            ReplyStrip(
                state: ReplyListening(voice()),
                hint: L10n.text(
                    "说「\(action.confirmTitle)」或「取消」", "Say \"\(action.confirmTitle)\" or \"Cancel\""
                ),
                fallback: L10n.text("没能判断，请点按钮", "Couldn't tell; use the buttons"),
                answered: answered.map {
                    ReplyAnswer(
                        heard: $0.heard,
                        choice: $0.confirmed ? action.confirmTitle : L10n.text("取消", "Cancel"))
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
