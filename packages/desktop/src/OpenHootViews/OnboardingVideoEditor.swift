import OpenHootInterface
import SwiftUI

/// The trailer is assembled from the same aircraft as the studio and the prototype.
struct OnboardingVideoEditor: View {
    let progress: Double

    static func target(_ p: Double) -> CGPoint {
        let drag = min(1, max(0, (p - 0.12) / 0.24))
        let audio = min(1, max(0, (p - 0.38) / 0.21))
        let play = min(1, max(0, (p - 0.66) / 0.2))
        return CGPoint(x: 44 + 140 * drag - 90 * audio + 83 * play, y: 36 + 104 * drag - 52 * audio + 14 * play)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                media
                VStack(spacing: 0) {
                    shot.frame(width: 228, height: 87)
                    HStack(spacing: 16) {
                        Image(systemName: "backward.end.fill")
                        Image(systemName: progress > 0.86 ? "pause.fill" : "play.fill")
                        Image(systemName: "forward.end.fill")
                        Spacer()
                        Text(progress >= 0.86 ? "00:00:03" : "00:00:00").monospacedDigit()
                    }.padding(.horizontal, 10).frame(height: 28)
                }
            }
            timeline
        }.frame(width: 360, height: 206).background(Color(white: 0.105)).foregroundStyle(.white)
            .font(.system(size: 13, weight: .medium))
    }

    private var media: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(L10n.text("项目素材", "Project media")).bold()
            let names = [L10n.text("镜头", "Shot"), L10n.text("片名", "Title"), L10n.text("音乐", "Music")]
            ForEach(0..<3, id: \.self) { i in
                HStack(spacing: 5) {
                    Image(systemName: ["airplane", "textformat", "waveform"][i])
                        .frame(width: 34, height: 20)
                        .background(
                            [Color.blue, .purple, .green][i].opacity(0.63), in: RoundedRectangle(cornerRadius: 4))
                    Text(names[i])
                    Spacer(minLength: 1)
                    if progress > [0.12, 0.38, 0.62][i] {
                        Image(systemName: "checkmark.circle.fill").symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.blue)
                    }
                }
            }
        }.padding(.horizontal, 9).frame(width: 132, height: 115).background(Color(white: 0.14))
    }

    private var shot: some View {
        ZStack {
            if progress > 0.12 {
                LinearGradient(
                    colors: [
                        Color(red: 0.06, green: 0.09, blue: 0.24), .indigo, Color(red: 1, green: 0.72, blue: 0.55),
                    ], startPoint: .top, endPoint: .bottom)
                if progress < 0.38 {
                    OnboardingPlane(progress: 1).frame(width: 143, height: 74)
                } else {
                    Text("Liftoff").italic().font(.system(size: 36, weight: .bold, design: .rounded))
                        .rotationEffect(.degrees(-7))
                    Image(systemName: "airplane").font(.system(size: 20)).rotationEffect(.degrees(-22))
                        .offset(x: 64, y: -18)
                }
            } else {
                Color(white: 0.055)
            }
        }
    }

    private var timeline: some View {
        ZStack(alignment: .topLeading) {
            Color(white: 0.08)
            if progress < 0.12 {
                Text(L10n.text("将素材拖到这里", "Drop media here")).foregroundStyle(.secondary)
                    .frame(width: 360, height: 91)
            }
            HStack(spacing: 3) {
                if progress > 0.12 {
                    ZStack {
                        LinearGradient(colors: [.blue, .indigo], startPoint: .top, endPoint: .bottom)
                        HStack {
                            ForEach(0..<3, id: \.self) { _ in OnboardingPlane(progress: 1).frame(width: 49, height: 28)
                            }
                        }
                    }.frame(width: 172, height: 37).clipShape(RoundedRectangle(cornerRadius: 5))
                }
                if progress >= 0.38 {
                    Text("Liftoff").italic().frame(width: 106, height: 37).background(
                        .purple, in: RoundedRectangle(cornerRadius: 5))
                }
            }.offset(x: 10, y: 12)
            if progress >= 0.62 {
                Canvas { ctx, _ in
                    for index in 0..<70 {
                        let h = 3 + 16 * abs(sin(Double(index) * 1.27) * cos(Double(index) * 0.23))
                        ctx.fill(
                            Path(CGRect(x: Double(index) * 4, y: 11 - h / 2, width: 2.4, height: h)),
                            with: .color(.mint))
                    }
                }.frame(width: 281, height: 22).background(.green.opacity(0.5)).offset(x: 10, y: 53)
            }
            if progress > 0.12 {
                Color.white.frame(width: 2, height: 85).offset(x: 12 + min(1, progress) * 220)
            }
        }.frame(width: 360, height: 91)
    }
}
