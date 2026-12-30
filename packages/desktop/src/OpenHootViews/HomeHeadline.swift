import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Home's one large title with a quiet line under it: the words dictated so far, what a capture is
/// doing, or an invitation while there is nothing to count. Its height never changes, so the stage
/// and the cards under it stay put.
struct HomeHeadline<Title: View, Note: View, Action: View>: View {
    /// A small window sets smaller letters.
    let compact: Bool
    /// A whole sentence takes about half of the window, so it is set smaller than a number.
    var sentence = false
    @ViewBuilder let title: () -> Title
    @ViewBuilder let note: () -> Note
    @ViewBuilder let action: () -> Action

    private var size: CGFloat { sentence ? (compact ? 50 : 68) : Self.size(compact: compact) }

    static func size(compact: Bool) -> CGFloat { compact ? 57 : 81 }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 8 : 12) {
            title().font(.system(size: size, weight: .semibold)).tightened(by: size * 0.045)
                .lineLimit(1).minimumScaleFactor(0.5)
                // Both sizes stand on the same line.
                .frame(height: compact ? 68 : 96, alignment: sentence ? .bottom : .center)
                .accessibilityAddTraits(.isHeader)
                // Large letters carry their own side bearing; the strokes start on the page's edge.
                .padding(.leading, -size * (sentence ? 0.064 : 0.05))
            HStack(spacing: 18) {
                note().font(.system(size: compact ? 14 : 16)).foregroundStyle(MainTheme.muted).lineLimit(1)
                Spacer(minLength: 0)
                action()
            }
            .frame(height: 22)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.top, compact ? 14 : 20)
    }
}

/// The dictated words, with their unit in the same large letters.
struct HomeWords: View {
    let words: Int
    let compact: Bool

    var body: some View {
        let size = HomeHeadline<EmptyView, EmptyView, EmptyView>.size(compact: compact)
        // One Chinese character is as heavy as several letters, so it is set smaller.
        let unit =
            AppPreferences.language() == .chinese
            ? Text(" 字").font(.system(size: size * 0.74, weight: .semibold))
            : Text(words == 1 ? " word" : " words")
        (Text(words.formatted()).monospacedDigit() + unit)
            .accessibilityLabel(L10n.text("语音输入 \(words) 字", "\(words) words dictated"))
            // Digits start closer to their edge than letters do.
            .padding(.leading, size * 0.017)
    }
}

/// The rest of the numbers in one line. A number that is still zero is left out.
struct HomeSummary: View {
    let openHootTasks: Int
    let savedMinutes: Int

    var body: some View {
        HStack(spacing: 5) {
            Text(Self.text(openHootTasks: openHootTasks, savedMinutes: savedMinutes))
            if savedMinutes > 0 {
                Image(systemName: "info.circle").font(.system(size: 13)).help(HomeStats.savedNote)
                    .accessibilityLabel(HomeStats.savedNote)
            }
        }
    }

    static func text(openHootTasks: Int, savedMinutes: Int) -> String {
        let time = HomeStats.saved(savedMinutes).map { "\($0.0) \($0.1)" }.joined(separator: " ")
        let requests = openHootTasks == 1 ? "request" : "requests"
        switch (openHootTasks > 0, savedMinutes > 0) {
        case (true, true):
            return L10n.text(
                "语音助手用了 \(openHootTasks) 次，比打字节省约 \(time)",
                "\(openHootTasks) Voice Assistant \(requests), about \(time) saved over typing")
        case (true, false):
            return L10n.text(
                "语音助手用了 \(openHootTasks) 次", "\(openHootTasks) Voice Assistant \(requests)")
        case (false, true):
            return L10n.text("比打字节省约 \(time)", "About \(time) saved over typing")
        case (false, false): return ""
        }
    }
}
