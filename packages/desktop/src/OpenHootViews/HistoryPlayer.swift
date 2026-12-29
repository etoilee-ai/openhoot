import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Plays the recording of the open entry. The waveform only shows; it takes no clicks.
struct HistoryPlayer: View {
    let player: RecordingPlayer

    var body: some View {
        let total = OpenHootHistory.clock(max(1, player.duration))
        HStack(spacing: 18) {
            Button(action: player.toggle) {
                Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.system(size: 16))
                    .offset(x: player.playing ? 0 : 1)
            }
            .buttonStyle(HistoryPlayStyle()).disabled(player.microphoneOn)
            .help(player.playing ? L10n.text("暂停（空格键）", "Pause (space)") : L10n.text("播放（空格键）", "Play (space)"))
            .accessibilityLabel(player.playing ? L10n.text("暂停", "Pause") : L10n.text("播放", "Play"))
            RecordingWave(
                levels: player.levels, played: player.duration > 0 ? player.position / player.duration : 0
            )
            .accessibilityElement().accessibilityLabel(L10n.text("录音", "The recording"))
            .accessibilityValue(clock(player.position, of: total))
            // Keeps the width of its longest form, so the waveform stays put while it plays.
            Text(clock(player.duration, of: total)).hidden().accessibilityHidden(true)
                .overlay(alignment: .trailing) { Text(clock(player.position, of: total)).fixedSize() }
                .font(.system(size: 13)).monospacedDigit().foregroundStyle(MainTheme.muted).lineLimit(1).fixedSize()
        }
        .frame(height: 56)
    }

    private func clock(_ position: Double, of total: String) -> String {
        let position = OpenHootHistory.clock(position)
        return L10n.text("\(position) / \(total)", "\(position) of \(total)")
    }
}

private struct HistoryPlayStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(MainTheme.panel).frame(width: 44, height: 44)
            .background(MainTheme.text.opacity(hovering ? 0.84 : 1), in: Circle()).contentShape(Circle())
            .opacity(configuration.isPressed ? 0.7 : 1)
            .onHover { hovering = $0 }
    }
}

/// How loud the recording is over its length, the part already played in ink.
struct RecordingWave: View {
    let levels: [Double]
    /// 0 to 1.
    let played: Double

    static let bar: CGFloat = 4
    private static let pitch: CGFloat = 7

    var body: some View {
        Canvas { context, size in
            let bars = Self.bars(levels, width: size.width)
            let step = bars.count > 1 ? (size.width - Self.bar) / CGFloat(bars.count - 1) : 0
            for (index, level) in bars.enumerated() {
                // Silence is a dot.
                let height = max(Self.bar, size.height * level)
                let rect = CGRect(
                    x: CGFloat(index) * step, y: (size.height - height) / 2, width: Self.bar, height: height)
                let done = Double(index) < played * Double(bars.count)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: Self.bar / 2),
                    with: .color(done ? MainTheme.text : MainTheme.strongLine))
            }
        }
    }

    /// One height for each bar that fits, 0 to 1: the loudest level in its share of the recording.
    static func bars(_ levels: [Double], width: CGFloat) -> [Double] {
        let count = Int((width + pitch - bar) / pitch)
        guard count > 0 else { return [] }
        guard !levels.isEmpty else { return Array(repeating: 0, count: count) }
        return (0..<count).map { index in
            let from = index * levels.count / count
            let to = max(from + 1, ((index + 1) * levels.count + count - 1) / count)
            return levels[from..<min(to, levels.count)].max() ?? 0
        }
    }
}
