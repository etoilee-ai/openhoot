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

/// The example uses no microphone and types nowhere.
struct SpeakingDisplaySetting: View {
    private var preference = SpeakingPreference()
    @State private var example: SpeakingExample?
    @State private var plays = 0

    static var note: String {
        L10n.text(
            "在密码框中听写时，两种文字模式都可能显示草稿。录制系统音频时，草稿还可能包含其他应用的语音。",
            "Both text modes can show drafts even when a password field is active. "
                + "If you record system audio, drafts may include speech from other apps.")
    }

    var body: some View {
        let title = L10n.text("说话时", "While you speak")
        VStack(alignment: .leading, spacing: 0) {
            SettingsControlRow(title, description: Self.note) {
                Button {
                    example = .first
                    plays += 1
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill").resizable().frame(width: 9, height: 10).accessibilityHidden(true)
                        Text(L10n.text("播放示例", "Play example")).font(.system(size: 13, weight: .medium))
                    }
                    .frame(height: 28)
                }
                .buttonStyle(.plain).accessibilityIdentifier("speaking.play")
            }
            HStack(alignment: .top, spacing: 20) {
                ForEach(AppPreferences.SpeakingDisplay.allCases, id: \.self) { option in
                    SpeakingDisplayTile(display: option, selected: option == preference.display) {
                        preference.display = option
                        if example != nil {
                            example = .first
                            plays += 1
                        }
                    }
                }
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .contain).accessibilityLabel(title)
            if let example {
                SpeakingExampleView(example: example, display: preference.display) { self.example = nil }.padding(
                    .top, 14)
            }
        }
        .padding(.bottom, 14)
        .task(id: plays) {
            while let step = example, let lasts = step.lasts {
                do { try await Task.sleep(for: lasts) } catch { return }
                // Closed meanwhile, or another display was chosen.
                guard !Task.isCancelled, example == step else { return }
                example = step.next
            }
        }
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

/// The example's script: one sentence said into a half-written message, then written.
enum SpeakingExample: Int {
    case first, more, heard, written

    /// How long a step stays. The last one stays until the example is closed.
    var lasts: Duration? {
        switch self {
        case .first: .milliseconds(600)
        case .more: .milliseconds(650)
        case .heard: .milliseconds(1200)
        case .written: nil
        }
    }

    var next: Self? { Self(rawValue: rawValue + 1) }

    /// The message around the insertion point.
    static var before: String { L10n.text("请", "Please ") }
    static var after: String { L10n.text("，再告诉大家。", " and let the team know.") }

    /// Heard so far: words that stay, then ones that may still change.
    var words: (firm: String, loose: String) {
        switch self {
        case .first: ("", L10n.text("把会议", "move"))
        case .more: (L10n.text("把会议", "move the "), L10n.text("改到", "meeting"))
        case .heard: (L10n.text("把会议改到", "move the meeting to "), L10n.text("周五", "Friday"))
        case .written: (L10n.text("把会议改到周五", "move the meeting to Friday"), "")
        }
    }

    var title: String {
        switch self {
        case .first, .more, .heard: L10n.text("正在听…", "Listening…")
        case .written: L10n.text("已写入", "Written")
        }
    }

    func note(_ display: AppPreferences.SpeakingDisplay) -> String {
        switch self {
        case .first, .more, .heard:
            switch display {
            case .voice: L10n.text("说完后才出现文字。", "The words appear when you finish.")
            case .bottom: L10n.text("草稿显示在屏幕底部。", "The draft appears at the bottom of the screen.")
            case .cursor: L10n.text("草稿跟随鼠标移动。", "The draft follows your pointer.")
            }
        case .written: L10n.text("文字已定稿。", "The text is final.")
        }
    }
}

private struct SpeakingExampleView: View {
    let example: SpeakingExample
    let display: AppPreferences.SpeakingDisplay
    let close: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            message
            VStack(alignment: .leading, spacing: 4) {
                Text(example.title).font(.system(size: 15, weight: .semibold))
                Text(example.note(display)).font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine).accessibilityAddTraits(.updatesFrequently)
            Button(action: close) {
                Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)).frame(width: 26, height: 26)
            }
            .buttonStyle(.plain).accessibilityLabel(L10n.text("关闭示例", "Close example"))
            .accessibilityIdentifier("speaking.close")
        }
        .padding(12).background(MainTheme.soft, in: RoundedRectangle(cornerRadius: 12))
    }

    private var message: some View {
        VStack(alignment: .leading, spacing: 4) {
            if example == .written {
                Text(SpeakingExample.before + example.words.firm + SpeakingExample.after).lineSpacing(5)
            } else {
                HStack(spacing: 0) {
                    Text(SpeakingExample.before)
                    Rectangle().fill(SpeakingInk.cursor).frame(width: 1.5, height: 17)
                    Text(SpeakingExample.after)
                }
                .lineLimit(1).frame(height: 22)
                spoken
            }
        }
        .font(.system(size: 14)).padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: 330, minHeight: 80, alignment: .topLeading)
        .background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(MainTheme.line) }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var spoken: some View {
        let (firm, loose) = example.words
        switch display {
        case .voice:
            SpeakingCapsule(step: example).frame(maxWidth: .infinity)
        case .bottom:
            SpeakingCapsule(words: firm + loose, step: example).frame(maxWidth: .infinity)
        case .cursor:
            SpeakingPointerText(firm: firm, loose: loose)
        }
    }
}

/// One of the three choices: a still picture of it, and its name.
private struct SpeakingDisplayTile: View {
    let display: AppPreferences.SpeakingDisplay
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 12) {
                SpeakingPicture(display: display).frame(height: 110)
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
        .accessibilityHint(SpeakingDisplaySetting.note)
        .accessibilityIdentifier("speaking.\(display.rawValue)")
    }
}

/// The display as it looks on screen, smaller.
private struct SpeakingPicture: View {
    let display: AppPreferences.SpeakingDisplay

    var body: some View {
        GeometryReader { tile in
            let scale = max(0.1, min(0.7, (tile.size.width - 24) / 300))
            Group {
                switch display {
                case .voice: SpeakingCapsule().scaleEffect(scale, anchor: .bottom).padding(.bottom, 16)
                case .bottom:
                    SpeakingCapsule(words: Self.words.firm + Self.words.loose).frame(width: 300).scaleEffect(
                        scale, anchor: .bottom
                    ).padding(.bottom, 16)
                case .cursor:
                    let (firm, loose) = Self.words
                    SpeakingPointerText(firm: firm, loose: loose).font(.system(size: 13)).padding(.horizontal, 8)
                }
            }
            .frame(
                width: tile.size.width, height: tile.size.height, alignment: display == .cursor ? .center : .bottom)
        }
    }

    static var words: (firm: String, loose: String) {
        (L10n.text("改到", "Move it to "), L10n.text("周五", "Friday"))
    }
}

private struct SpeakingCapsule: View {
    var words: String?
    var step: SpeakingExample?

    var body: some View {
        HStack(spacing: 10) {
            SpeakingBars(step: step)
            if let words {
                Text(words).font(.system(size: 14)).foregroundStyle(MainTheme.panel)
                    .lineLimit(1).truncationMode(.head)
            }
        }
        .padding(.horizontal, 14).frame(height: 36)
        .background(MainTheme.text, in: Capsule())
        .shadow(color: .black.opacity(0.22), radius: 6, y: 4)
        .fixedSize(horizontal: words == nil, vertical: true)
    }
}

/// Keep the arrow separate from the insertion point in the example message.
private struct SpeakingPointerText: View {
    let firm: String
    let loose: String

    var body: some View {
        HStack(alignment: .top, spacing: 1) {
            Image(nsImage: NSCursor.arrow.image)
                .resizable().scaledToFit().frame(width: 22, height: 22).scaleEffect(1.5).accessibilityHidden(true)
            (Text(firm) + Text(loose).foregroundStyle(MainTheme.muted))
                .lineLimit(1).truncationMode(.head)
                .overlay(alignment: .bottom) { Rectangle().fill(SpeakingInk.cursor).frame(height: 1) }
                .padding(.horizontal, 8).frame(height: 28)
                .background {
                    RoundedRectangle(cornerRadius: 7).fill(MainTheme.panel)
                        .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                }
                .padding(.top, 8)
        }
    }
}

/// The voice as eleven bars.
private struct SpeakingBars: View {
    let step: SpeakingExample?
    @ReduceMotion private var reduceMotion
    private static let heights: [CGFloat] = [5.5, 7.3, 9.3, 11.6, 13.6, 14.6, 13.6, 11.6, 9.3, 7.3, 5.5]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Self.heights.indices, id: \.self) { index in
                let offset = (step?.rawValue ?? 0) * 3
                Capsule().fill(MainTheme.panel).frame(
                    width: 2, height: Self.heights[(index + offset) % Self.heights.count])
            }
        }
        .frame(height: 20)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.3), value: step)
    }
}

private enum SpeakingInk {
    static let cursor = Color(red: 0, green: 0.48, blue: 1).opacity(0.88)
}
