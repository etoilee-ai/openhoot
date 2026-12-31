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

    var body: some View {
        let title = L10n.text("说话时", "While you speak")
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 15, weight: .semibold))
            HStack(alignment: .top, spacing: SpeakingDisplayTile.spacing) {
                ForEach(AppPreferences.SpeakingDisplay.allCases, id: \.self) { option in
                    SpeakingDisplayTile(display: option, selected: option == preference.display) {
                        preference.display = option
                    }
                    .accessibilityHint(option.disclosure)
                }
            }
            .overlay(alignment: .top) {
                SpeakingPictures().frame(height: SpeakingDisplayTile.pictureHeight)
                    .allowsHitTesting(false).accessibilityHidden(true)
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .contain).accessibilityLabel(title)
        }
        .padding(.vertical, MainTheme.rowInset)
    }
}

extension AppPreferences.SpeakingDisplay {
    var title: String {
        switch self {
        case .voice: L10n.text("底部仅显示声波", "Waveform at the bottom")
        case .bottom: L10n.text("底部显示文字", "Text at the bottom")
        case .cursor: L10n.text("光标下方显示文字", "Text below the cursor")
        }
    }

    fileprivate var disclosure: String {
        switch self {
        case .voice: ""
        case .bottom:
            L10n.text(
                "即使光标在密码框中，屏幕上也会显示实时文字。录制系统音频时，还可能显示其他应用里的语音内容。",
                "Drafts appear on screen even in password fields. If you record system audio, "
                    + "drafts may also include speech from other apps.")
        case .cursor:
            L10n.text(
                "草稿显示在文字光标下方，停录后再输入。无法定位光标时，底部仅显示声波。",
                "Drafts appear below the text cursor until you stop speaking. "
                    + "If the cursor is unavailable, only the waveform appears.")
        }
    }
}

private struct SpeakingDisplayTile: View {
    static let spacing: CGFloat = 20
    static let pictureHeight: CGFloat = 104
    let display: AppPreferences.SpeakingDisplay
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                RoundedRectangle(cornerRadius: 12).fill(MainTheme.soft)
                    .frame(height: Self.pictureHeight)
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
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("speaking.\(display.rawValue)")
    }
}

/// The buttons and their labels stay outside the animation. The pictures never focus an editor.
private struct SpeakingPictures: View {
    private static let colors = Array(repeating: Color.white.opacity(0.95), count: WaveformEngine.bars)
    @ReduceMotion private var reduceMotion
    @State private var visible = false

    var body: some View {
        let phrases =
            AppPreferences.language() == .chinese
            ? ["周五", "周五下午", "周五下午见"] : ["See", "See you", "See you Friday"]
        let paused = reduceMotion || !visible
        GeometryReader { row in
            let spacing = SpeakingDisplayTile.spacing
            let width = max(0, row.size.width - 2 * spacing) / 3
            let height = max(0, row.size.height - 14)
            let scale = min(1, max(0, width - 24) / 180)
            TimelineView(.animation(minimumInterval: 1 / 24, paused: paused)) { context in
                let preview = SpeakingPreview(time: paused ? nil : context.date.timeIntervalSinceReferenceDate)
                let words = phrases[preview.step]
                let bars = WaveformBars(heights: preview.heights, colors: Self.colors)
                HStack(spacing: spacing) {
                    ForEach(AppPreferences.SpeakingDisplay.allCases, id: \.self) { option in
                        DictationListeningLine(caption: option == .bottom ? words : nil) { bars }
                            .dictationCapsule()
                            .scaleEffect(scale, anchor: .bottom)
                            .frame(width: width, height: height, alignment: .bottom)
                            .overlay(alignment: .top) {
                                if option == .cursor {
                                    let previous = preview.step == 0 ? "" : phrases[preview.step - 1]
                                    SpeakingField(
                                        confirmed: previous, provisional: String(words.dropFirst(previous.count))
                                    ).padding(.top, 8)
                                }
                            }
                    }
                }
                .animation(paused ? nil : .easeOut(duration: 0.2), value: words)
            }
        }
        .onScrollVisibilityChange(threshold: 0.01) { visible = $0 }
    }
}

private struct SpeakingField: View {
    let confirmed: String
    let provisional: String

    var body: some View {
        RoundedRectangle(cornerRadius: 7).fill(MainTheme.panel)
            .overlay { RoundedRectangle(cornerRadius: 7).strokeBorder(MainTheme.line) }
            .frame(maxWidth: 140, minHeight: 24, maxHeight: 24)
            .overlay(alignment: .leading) {
                Rectangle().fill(Color.blue).frame(width: 1.5, height: 14).padding(.leading, 14)
            }
            .overlay(alignment: .topLeading) {
                if let draft = CaretDraft(confirmed: confirmed, provisional: provisional) {
                    CaretDraftBubble(draft: draft, fontSize: 12).offset(y: 16)
                }
            }
    }
}

/// The three previews share a clock and use only sample words.
struct SpeakingPreview {
    let step: Int
    let heights: [Double]

    @MainActor init(time: TimeInterval?) {
        let period = 4.8
        let phase = time?.truncatingRemainder(dividingBy: period) ?? 3.4
        step = phase < 1.2 ? 0 : phase < 2.4 ? 1 : 2
        heights = (0..<WaveformEngine.bars).map {
            0.12 + 0.85 * WaveformEngine.idle(bar: $0, at: phase * 2)
        }
    }
}
