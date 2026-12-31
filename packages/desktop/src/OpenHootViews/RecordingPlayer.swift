import AVFoundation
import Observation
import OpenHootDesktop
import OpenHootInterface
import SwiftUI

/// Plays one dictation's recording at a time, from where it was paused.
@MainActor
@Observable
final class RecordingPlayer: NSObject, AVAudioPlayerDelegate {
    private(set) var playing = false
    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var url: URL?

    /// Read as it plays, never observed.
    var elapsed: TimeInterval { player?.currentTime ?? 0 }

    func toggle(_ url: URL) {
        if self.url == url, let player {
            if playing { player.pause() } else { player.play() }
            playing.toggle()
            return
        }
        stop()
        guard let player = try? AVAudioPlayer(contentsOf: url) else { return }
        player.delegate = self
        self.player = player
        self.url = url
        playing = player.play()
    }

    func seek(_ url: URL, to share: Double) {
        if self.url != url || !playing { toggle(url) }
        guard let player else { return }
        player.currentTime = min(max(0, share), 0.999) * player.duration
    }

    func stop() {
        player?.stop()
        player = nil
        url = nil
        playing = false
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let finished = ObjectIdentifier(player)
        Task { @MainActor in
            if self.player.map(ObjectIdentifier.init) == finished { self.stop() }
        }
    }
}

/// The round play button, the recording's shape and the time played of its length.
struct RecordingPlayerBar: View {
    let player: RecordingPlayer
    let url: URL
    let shape: DictationRecordings.Shape
    /// A recording never plays into a live microphone.
    let enabled: Bool

    private var label: String { player.playing ? L10n.text("暂停", "Pause") : L10n.text("播放录音", "Play recording") }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !player.playing)) { _ in
            let elapsed = player.elapsed
            HStack(spacing: 18) {
                Button {
                    player.toggle(url)
                } label: {
                    Image(systemName: player.playing ? "pause.fill" : "play.fill")
                        .font(.system(size: 16)).foregroundStyle(MainTheme.panel)
                        .offset(x: player.playing ? 0 : 1)
                        .frame(width: 44, height: 44)
                        .background(MainTheme.primaryButton, in: Circle()).contentShape(Circle())
                }
                .buttonStyle(.plain).help(label).accessibilityLabel(label)
                RecordingBars(levels: shape.levels, progress: elapsed / shape.seconds) {
                    player.seek(url, to: $0)
                }
                .frame(height: 44)
                Text("\(Self.time(elapsed)) / \(Self.time(shape.seconds))")
                    .font(.system(size: 13)).monospacedDigit().foregroundStyle(MainTheme.muted)
                    .lineLimit(1).fixedSize()
            }
        }
        .frame(height: 56).disabled(!enabled).opacity(enabled ? 1 : 0.45)
    }

    static func time(_ seconds: Double) -> String {
        let whole = max(0, Int(seconds.rounded()))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// Round bars as high as the recording is loud, as many as fit; what has played in ink.
private struct RecordingBars: View {
    let levels: [Double]
    let progress: Double
    let seek: (Double) -> Void
    private static let width: CGFloat = 4
    private static let pitch: CGFloat = 7

    var body: some View {
        GeometryReader { area in
            Canvas { context, size in
                let count = Int((size.width - Self.width) / Self.pitch) + 1
                guard count > 1, !levels.isEmpty else { return }
                let step = (size.width - Self.width) / CGFloat(count - 1)
                let played = Int((Double(count) * min(1, max(0, progress))).rounded())
                for index in 0..<count {
                    let from = min(levels.count - 1, index * levels.count / count)
                    let to = max(from + 1, min(levels.count, (index + 1) * levels.count / count))
                    let level = min(1, max(0, levels[from..<to].max() ?? 0))
                    let height = max(Self.width, size.height * level)
                    let bar = CGRect(
                        x: CGFloat(index) * step, y: (size.height - height) / 2, width: Self.width, height: height)
                    context.fill(
                        Capsule(style: .circular).path(in: bar),
                        with: .color(index < played ? MainTheme.text : MainTheme.strongLine))
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { point in seek(point.x / max(1, area.size.width)) }
        }
        .accessibilityHidden(true)
    }
}
