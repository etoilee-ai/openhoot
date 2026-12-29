import OpenHootInterface
import SwiftUI

/// What shows while someone speaks: three pictures to choose from, and an example that plays the
/// chosen one. The example uses no microphone and types nowhere.
struct SpeakingDisplaySetting: View {
    private let defaults: UserDefaults
    // Both keys are watched, and read as `AppPreferences.speakingDisplay()` reads them.
    @AppStorage private var chosen: String?
    @AppStorage private var liveText: Bool
    @State private var example: SpeakingExample?
    /// Playing again starts over.
    @State private var plays = 0

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        _chosen = AppStorage(AppPreferences.speakingDisplayKey, store: defaults)
        _liveText = AppStorage(wrappedValue: false, AppPreferences.capsuleLiveTextKey, store: defaults)
    }

    private var display: AppPreferences.SpeakingDisplay {
        chosen.flatMap(AppPreferences.SpeakingDisplay.init) ?? (liveText ? .bottom : .voice)
    }

    static var note: String {
        L10n.text(
            "在密码框里说的话也会显示；录制系统音频时，还可能显示其他应用里的话。「只显示声音」不显示文字。应用不给光标位置时，「在光标旁」改到屏幕底部。",
            "Words can show in password fields too, and include other apps’ sound if you record it. "
                + "Voice only shows none. By the cursor moves to the bottom when an app hides its cursor.")
    }

    var body: some View {
        let title = L10n.text("说话时", "While you speak")
        VStack(alignment: .leading, spacing: 0) {
            SettingsControlRow(title, note: Text(Self.note), alignment: .top) {
                Button {
                    example = .first
                    plays += 1
                } label: {
                    HStack(spacing: 6) {
                        PlayMark().fill().frame(width: 9, height: 10).accessibilityHidden(true)
                        Text(L10n.text("播放示例", "Play example")).font(.system(size: 13, weight: .medium))
                    }
                    .frame(height: 28)
                }
                .buttonStyle(PlainWordStyle()).accessibilityIdentifier("speaking.play")
            }
            HStack(alignment: .top, spacing: 20) {
                ForEach(AppPreferences.SpeakingDisplay.allCases, id: \.self) { option in
                    SpeakingDisplayTile(display: option, selected: option == display) {
                        example = nil
                        AppPreferences.setSpeakingDisplay(option, in: defaults)
                    }
                }
            }
            .padding(.horizontal, 4)
            .accessibilityElement(children: .contain).accessibilityLabel(title)
            if let example {
                SpeakingExampleView(example: example, display: display) { self.example = nil }.padding(.top, 14)
            }
        }
        .padding(.bottom, 14)
        .task(id: plays) {
            while let step = example, let lasts = step.lasts {
                do { try await Task.sleep(for: lasts) } catch { return }
                // Closed meanwhile, or another display was chosen.
                guard example == step else { return }
                example = step.next
            }
        }
    }
}

extension AppPreferences.SpeakingDisplay {
    var title: String {
        switch self {
        case .voice: L10n.text("只显示声音", "Voice only")
        case .bottom: L10n.text("在屏幕底部", "At the bottom")
        case .cursor: L10n.text("在光标旁", "By the cursor")
        }
    }
}

/// The example's script: one sentence said into a half-written message, checked, then written.
enum SpeakingExample: Int {
    case first, more, heard, checking, written

    /// How long a step stays. The last one stays until the example is closed.
    var lasts: Duration? {
        switch self {
        case .first: .milliseconds(600)
        case .more: .milliseconds(650)
        case .heard: .milliseconds(1200)
        case .checking: .milliseconds(1450)
        case .written: nil
        }
    }

    var next: Self? { Self(rawValue: rawValue + 1) }

    /// The message around the cursor.
    static var before: String { L10n.text("请", "Please ") }
    static var after: String { L10n.text("，再告诉大家。", " and let the team know.") }

    /// Heard so far: words that stay, then ones that may still change.
    var words: (firm: String, loose: String) {
        switch self {
        case .first: ("", L10n.text("把会议", "move"))
        case .more: (L10n.text("把会议", "move the "), L10n.text("改到", "meeting"))
        case .heard: (L10n.text("把会议改到", "move the meeting to "), L10n.text("周五", "Friday"))
        case .checking, .written: (L10n.text("把会议改到周五", "move the meeting to Friday"), "")
        }
    }

    var title: String {
        switch self {
        case .first, .more, .heard: L10n.text("正在听…", "Listening…")
        case .checking: L10n.text("正在检查…", "Checking…")
        case .written: L10n.text("已写入", "Written")
        }
    }

    func note(_ display: AppPreferences.SpeakingDisplay) -> String {
        switch self {
        case .first, .more, .heard:
            display == .voice
                ? L10n.text("说完后才出现文字。", "The words appear when you finish.")
                : L10n.text("灰色的字还可能变。", "Gray words may still change.")
        case .checking: L10n.text("正在检查用词。", "Checking the wording.")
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
            .buttonStyle(PlainWordStyle()).accessibilityLabel(L10n.text("关闭示例", "Close example"))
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
                .frame(height: 22)
                spoken
            }
        }
        .font(.system(size: 14)).padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: 330, minHeight: 74, alignment: .topLeading)
        .background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).strokeBorder(MainTheme.line) }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var spoken: some View {
        let (firm, loose) = example.words
        switch display {
        case .voice:
            SpeakingBars().padding(.horizontal, 9).padding(.vertical, 4)
                .background(MainTheme.text, in: RoundedRectangle(cornerRadius: 5)).frame(maxWidth: .infinity)
        case .bottom:
            (Text(firm) + Text(loose).foregroundStyle(SpeakingInk.loose)).foregroundStyle(MainTheme.panel)
                .lineLimit(1).padding(.horizontal, 9).frame(height: 30)
                .background(MainTheme.text, in: RoundedRectangle(cornerRadius: 5)).frame(maxWidth: .infinity)
        case .cursor:
            HStack(spacing: 0) {
                Text(SpeakingExample.before).hidden()
                SpeakingMarkedText(firm: firm, loose: loose).padding(.horizontal, 6).frame(height: 28)
                    .background {
                        RoundedRectangle(cornerRadius: 5).fill(MainTheme.panel)
                            .shadow(color: .black.opacity(0.16), radius: 2, y: 1)
                    }
            }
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
                    .lineLimit(1).frame(height: 20)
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
            let scale = min(0.6, (tile.size.width - 24) / SpeakingPanel.width)
            Group {
                switch display {
                case .voice: SpeakingCapsule().scaleEffect(scale, anchor: .bottom).padding(.bottom, 16)
                case .bottom: SpeakingPanel().scaleEffect(scale, anchor: .bottom).padding(.bottom, 16)
                case .cursor:
                    let (firm, loose) = Self.words
                    SpeakingMarkedText(firm: firm, loose: loose).font(.system(size: 13)).padding(10)
                        .background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 7))
                }
            }
            .frame(
                width: tile.size.width, height: tile.size.height, alignment: display == .cursor ? .center : .bottom)
        }
    }

    static var words: (firm: String, loose: String) {
        (L10n.text("我们改到", "Let’s move it to "), L10n.text("周一", "Monday"))
    }
}

private struct SpeakingCapsule: View {
    var body: some View {
        SpeakingBars().frame(width: 108, height: 34).modifier(SpeakingSkin(radius: 3))
    }
}

private struct SpeakingPanel: View {
    static let width: CGFloat = 320

    var body: some View {
        let (firm, loose) = SpeakingPicture.words
        VStack(alignment: .leading, spacing: 0) {
            (Text(firm) + Text(loose).foregroundStyle(SpeakingInk.loose)).font(.system(size: 14))
                .foregroundStyle(MainTheme.panel).padding(.horizontal, 14).frame(height: 20).padding(.top, 8)
            SpeakingBars().padding(.leading, 16).frame(height: 30)
        }
        .frame(width: Self.width, alignment: .leading).modifier(SpeakingSkin(radius: 4))
    }
}

/// Words that are not in the text yet, as macOS marks them.
private struct SpeakingMarkedText: View {
    let firm: String
    let loose: String

    var body: some View {
        (Text(firm) + Text(loose).foregroundStyle(MainTheme.muted)).lineLimit(1)
            .overlay(alignment: .bottom) { Rectangle().fill(SpeakingInk.cursor).frame(height: 1) }
    }
}

/// The voice as eleven bars.
private struct SpeakingBars: View {
    private static let heights: [CGFloat] = [5.5, 7.3, 9.3, 11.6, 13.6, 14.6, 13.6, 11.6, 9.3, 7.3, 5.5]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Self.heights.indices, id: \.self) { index in
                Capsule().fill(MainTheme.panel).frame(width: 2, height: Self.heights[index])
            }
        }
        .frame(height: 20)
    }
}

private struct SpeakingSkin: ViewModifier {
    let radius: CGFloat

    func body(content: Content) -> some View {
        content.background {
            RoundedRectangle(cornerRadius: radius).fill(MainTheme.text)
                .shadow(color: .black.opacity(0.22), radius: 6, y: 4)
        }
    }
}

private enum SpeakingInk {
    static let cursor = Color(red: 0, green: 0.48, blue: 1).opacity(0.88)
    static let loose = Color.white.opacity(0.55)
}

private struct PlayMark: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: rect.minX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}
