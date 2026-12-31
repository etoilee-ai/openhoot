import AppKit
import OpenHootInterface
import SwiftUI

struct SpeakingPreference: DynamicProperty {
    @AppStorage(AppPreferences.speakingDisplayKey) private var choice: String?
    @AppStorage(AppPreferences.capsuleLiveTextKey) private var liveText = false

    var display: AppPreferences.SpeakingDisplay {
        get { .init(choice: choice, liveText: liveText) }
        nonmutating set { choice = newValue.rawValue }
    }
}

struct SpeakingDisplaySetting: View {
    private var preference = SpeakingPreference()
    @State private var pending: AppPreferences.SpeakingDisplay?

    var body: some View {
        let title = L10n.text("说话时", "While you speak")
        let disclosure = L10n.text(
            "即使光标在密码框中，屏幕上也会显示实时文字。录制系统音频时，还可能显示其他应用里的语音内容。",
            "Drafts appear on screen even in password fields. If you record system audio, "
                + "drafts may also include speech from other apps.")
        let phrases =
            AppPreferences.language() == .chinese
            ? ["周五", "周五下午", "周五下午见"] : ["See", "See you", "See you Friday"]
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 15, weight: .semibold))
            if let option = pending {
                VStack(alignment: .leading, spacing: 16) {
                    Text(disclosure).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Spacer()
                        Button(L10n.text("取消", "Cancel")) { pending = nil }
                            .buttonStyle(MainButtonStyle()).accessibilityIdentifier("speaking.cancel")
                        Button(option.title) {
                            preference.display = option
                            pending = nil
                        }
                        .buttonStyle(MainButtonStyle(primary: true))
                        .accessibilityHint(disclosure).accessibilityIdentifier("speaking.confirm")
                    }
                }
                .padding(16).frame(minHeight: 134)
                .background(MainTheme.soft, in: RoundedRectangle(cornerRadius: 12))
            } else {
                HStack(alignment: .top, spacing: 20) {
                    ForEach(AppPreferences.SpeakingDisplay.allCases, id: \.self) { option in
                        SpeakingDisplayTile(display: option, selected: option == preference.display, phrases: phrases) {
                            if preference.display == .voice && option != .voice {
                                pending = option
                            } else {
                                preference.display = option
                            }
                        }
                        .accessibilityHint(option == .voice ? "" : disclosure)
                    }
                }
                .padding(.horizontal, 4)
                .accessibilityElement(children: .contain).accessibilityLabel(title)
            }
        }
        .padding(.vertical, MainTheme.rowInset)
        .onDisappear { pending = nil }
    }
}

extension AppPreferences.SpeakingDisplay {
    var title: String {
        switch self {
        case .voice: L10n.text("底部仅显示声波", "Waveform at the bottom")
        case .bottom: L10n.text("底部显示文字", "Text at the bottom")
        case .cursor: L10n.text("鼠标旁显示文字", "Text by the pointer")
        }
    }
}

private struct SpeakingDisplayTile: View {
    let display: AppPreferences.SpeakingDisplay
    let selected: Bool
    let phrases: [String]
    let action: () -> Void
    @State private var hovering = false
    @ReduceMotion private var reduceMotion

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                TimelineView(.animation(minimumInterval: 1 / 24, paused: reduceMotion)) { context in
                    let preview = SpeakingPreview(
                        time: reduceMotion ? nil : context.date.timeIntervalSinceReferenceDate)
                    picture(preview)
                }
                .frame(height: 104)
                .background(MainTheme.soft).clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay {
                    if selected {
                        RoundedRectangle(cornerRadius: 16).strokeBorder(MainTheme.text, lineWidth: 2).padding(-4)
                    }
                }
                .accessibilityHidden(true)
                Text(display.title).font(.system(size: 14, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected || hovering ? MainTheme.text : MainTheme.muted)
                    .lineLimit(1).minimumScaleFactor(0.88).frame(height: 20)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("speaking.\(display.rawValue)")
    }

    private func picture(_ preview: SpeakingPreview) -> some View {
        let words = phrases[preview.step]
        return GeometryReader { tile in
            let scale = min(1, max(0, tile.size.width - 24) / 180)
            DictationListeningLine(caption: display == .bottom ? words : nil) {
                WaveformBars(
                    heights: preview.heights, colors: Array(repeating: .white.opacity(0.95), count: WaveformEngine.bars)
                )
            }
            .dictationCapsule()
            .scaleEffect(scale, anchor: .bottom)
            .frame(width: tile.size.width, height: tile.size.height - 14, alignment: .bottom)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: words)

            if display == .cursor {
                HStack(alignment: .top, spacing: -DictationCursorText.margin) {
                    Image(nsImage: NSCursor.arrow.image)
                        .resizable().scaledToFit().frame(width: 24, height: 24).scaleEffect(1.5)
                        .padding(.top, 11)
                    DictationCursorText(caption: words)
                }
                .frame(width: 146, alignment: .leading)
                .scaleEffect(scale)
                .position(x: tile.size.width / 2 + preview.offset.width, y: 28 + preview.offset.height)
            }
        }
    }
}

/// The three previews share a clock. No microphone, live text or pointer tracking is involved.
struct SpeakingPreview {
    let step: Int
    let heights: [Double]
    let offset: CGSize

    @MainActor init(time: TimeInterval?) {
        let period = 4.8
        let phase = time?.truncatingRemainder(dividingBy: period) ?? 3.4
        step = phase < 1.2 ? 0 : phase < 2.4 ? 1 : 2
        heights = (0..<WaveformEngine.bars).map {
            0.12 + 0.85 * WaveformEngine.idle(bar: $0, at: phase * 2)
        }
        let angle = phase * 2 * .pi / period
        offset = time == nil ? .zero : CGSize(width: 9 * sin(angle), height: 4 * sin(2 * angle))
    }
}
