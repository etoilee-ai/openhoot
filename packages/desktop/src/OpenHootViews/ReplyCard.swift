import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

// The reply card places the available actions above a live speech indicator.

/// The microphone level the reply strip's waveform follows.
private struct ReplyMeterKey: EnvironmentKey {
    static let defaultValue: LevelMeter? = nil
}

extension EnvironmentValues {
    var replyMeter: LevelMeter? {
        get { self[ReplyMeterKey.self] }
        set { self[ReplyMeterKey.self] = newValue }
    }
}

/// One answer on a reply card. The confirming answer of a confirmation is blue; once answered, the
/// chosen one turns white with a check and the others fade.
struct ReplyAnswerStyle: ButtonStyle {
    var primary = false
    var chosen: Bool? = nil
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            if chosen == true {
                Image(systemName: "checkmark").font(.system(size: 9.5, weight: .bold))
                    .accessibilityHidden(true)
            }
            configuration.label.lineLimit(1).truncationMode(.tail)
        }
        .font(.system(size: 11.5, weight: .medium))
        .foregroundStyle(chosen == true ? Color.black : primary ? Color.white : Palette.text)
        .padding(.horizontal, 13)
        .frame(height: 26)
        .background(background, in: Capsule())
        .contentShape(Capsule())
        .opacity(
            chosen == false
                ? 0.3 : chosen == true ? 1 : !enabled ? 0.45 : configuration.isPressed ? 0.7 : 1)
    }

    private var background: Color {
        if chosen == true { return .white }
        // Apple's dark-mode system blue.
        return primary ? Color(red: 0x0A / 255, green: 0x84 / 255, blue: 1) : .white.opacity(0.12)
    }
}

/// The bottom of a reply card: OpenHoot listening, the words of a reply as they come, what it made of
/// them, or why it does not listen.
struct ReplyStrip: View {
    let state: ReplyListening
    /// What to say while OpenHoot listens.
    let hint: String
    /// When the model could not judge a reply: the card's buttons, or where else to answer.
    let fallback: String
    /// What the strip says while OpenHoot cannot listen to this card.
    var idle: String? = nil
    /// Set once the card was answered: the heard words, or the answer clicked.
    var answered: ReplyAnswer? = nil
    let again: () -> Void
    @Environment(\.replyMeter) private var meter

    var body: some View {
        HStack(spacing: 8) { content }
            .font(.system(size: 12))
            .lineLimit(1)
            .frame(maxWidth: .infinity, minHeight: 27, alignment: .leading)
            .padding(.top, 10)
            .overlay(alignment: .top) {
                Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("island.spokenReply")
    }

    @ViewBuilder
    private var content: some View {
        if let answered {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                .foregroundStyle(Palette.done).accessibilityHidden(true)
            Text(verbatim: answered.line).foregroundStyle(Palette.muted)
        } else {
            switch state {
            case .off: if let idle { muted(idle) }
            case .listening:
                wave()
                muted(L10n.text("在听 · ", "Listening · ") + hint)
            case .hearing(let text, let tentative):
                wave()
                (Text(verbatim: text).foregroundStyle(Palette.text)
                    + Text(verbatim: tentative).foregroundStyle(Palette.text.opacity(0.55)))
                    .truncationMode(.head)
            case .judging(let heard):
                ProgressView().controlSize(.mini).accessibilityHidden(true)
                quoted(heard)
                muted(L10n.text("正在判断", "Judging")).fixedSize()
            case .heard(let heard):
                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Palette.done).accessibilityHidden(true)
                muted(Self.said(heard))
            case .unclear(let heard):
                wave()
                quoted(heard)
                Text(L10n.text("没听懂，再说一次", "Not clear, say it again"))
                    .foregroundStyle(Palette.running).fixedSize()
            case .failed(let heard):
                quoted(heard)
                muted(fallback).fixedSize()
                Spacer(minLength: 4)
                speakAgain
            case .ended: speakAgain
            case .paused:
                wave(paused: true)
                muted(L10n.text("说完这件事再听", "Listening after you finish"))
            }
        }
    }

    /// Also read outside the view, by `ReplyAnswer`; plain text, so any actor may ask.
    nonisolated static func said(_ text: String) -> String {
        L10n.text("你说「\(text)」", "You said \"\(text)\"")
    }

    private func quoted(_ text: String) -> some View {
        Text(verbatim: L10n.text("「\(text)」", "\"\(text)\"")).foregroundStyle(Palette.text)
    }

    private func muted(_ text: String) -> some View {
        Text(verbatim: text).foregroundStyle(Palette.muted)
    }

    /// The listening gradient, answering the voice; grey and still while listening waits.
    @ViewBuilder
    private func wave(paused: Bool = false) -> some View {
        if let meter {
            Waveform(meter: meter, active: !paused, weak: false, listening: !paused)
                .saturation(paused ? 0 : 1)
                .opacity(paused ? 0.45 : 1)
                .accessibilityHidden(true)
        }
    }

    private var speakAgain: some View {
        Button(action: again) {
            Label(L10n.text("再说一次", "Speak again"), systemImage: "mic.fill")
                .font(.system(size: 11.5, weight: .medium))
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(Color.white.opacity(0.1), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.text)
        .accessibilityIdentifier("island.listenAgain")
    }
}

/// How a reply card was answered, shown until it closes.
struct ReplyAnswer: Equatable {
    /// The words OpenHoot heard, when the answer was spoken.
    let heard: String?
    /// The answer as its button reads.
    let choice: String?

    var line: String {
        if let heard { return ReplyStrip.said(heard) }
        guard let choice else { return L10n.text("已回复", "Replied") }
        return L10n.text("已选「\(choice)」", "Chose \"\(choice)\"")
    }
}

extension ReplyListening {
    /// How a card tells the listener's state: getting ready already counts as listening.
    package init(_ state: SpokenReplyState) {
        switch state {
        case .preparing, .listening: self = .listening
        case .hearing(let text, let tentative): self = .hearing(text, tentative: tentative)
        case .judging(let heard): self = .judging(heard: heard)
        case .heard(let heard): self = .heard(heard)
        case .unclear(let heard): self = .unclear(heard: heard)
        case .failed(let heard): self = .failed(heard: heard)
        case .ended: self = .ended
        case .paused: self = .paused
        case .unavailable: self = .off
        }
    }
}
