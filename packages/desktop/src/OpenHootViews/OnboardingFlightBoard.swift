import OpenHootInterface
import SwiftUI

private func flightEase(_ value: Double, _ start: Double, _ end: Double) -> Double {
    let t = min(1, max(0, (value - start) / (end - start)))
    return t * t * (3 - 2 * t)
}

/// Both the prototype link and the outer pointer follow the same playhead.
struct OnboardingFlightBoard: View {
    let progress: Double

    private let ink = Color(red: 0.10, green: 0.12, blue: 0.19)
    private let violet = Color(red: 0.39, green: 0.23, blue: 0.91)

    private static func linkEnd(_ progress: Double) -> CGFloat {
        110 + 46 * flightEase(progress, 0.12, 0.66)
    }

    static func target(_ progress: Double) -> CGPoint {
        let move = flightEase(progress, 0.67, 0.90)
        return CGPoint(x: linkEnd(progress) + 45 * move, y: 94 + 68 * move)
    }

    var body: some View {
        ZStack {
            Canvas { context, size in
                var dots = Path()
                for y in stride(from: 8, to: Int(size.height), by: 14) {
                    for x in stride(from: 5, to: Int(size.width), by: 14) {
                        dots.addEllipse(in: CGRect(x: x, y: y, width: 2, height: 2))
                    }
                }
                context.fill(dots, with: .color(ink.opacity(0.16)))
            }
            phone(launch: false).position(x: 65, y: 104)
            phone(launch: true).position(x: 201, y: 104)
            link
            annotation
        }
        .frame(width: 360, height: 206)
        .foregroundStyle(ink)
        .background(Color(white: 0.985))
    }

    private var link: some View {
        let end = Self.linkEnd(progress)
        return ZStack {
            Path { path in
                path.move(to: CGPoint(x: 110, y: 94))
                path.addLine(to: CGPoint(x: end, y: 94))
            }
            .stroke(violet, lineWidth: 4)
            Circle().fill(violet).frame(width: 10, height: 10).position(x: 110, y: 94)
            Image(systemName: "chevron.right")
                .font(.system(size: 15, weight: .black)).foregroundStyle(violet)
                .position(x: end - 4, y: 94).opacity(flightEase(progress, 0.18, 0.30))
        }
    }

    private func phone(launch: Bool) -> some View {
        let shell = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let ready = flightEase(progress, 0.57, 0.72)
        let press = flightEase(progress, 0.88, 0.93) - flightEase(progress, 0.93, 1)
        return ZStack {
            shell.fill(.white).shadow(color: .black.opacity(0.13), radius: 3, y: 2)
            shell.strokeBorder(ink, lineWidth: 3)
            Capsule().frame(width: 24, height: 6).position(x: 45, y: 9)
            Capsule().frame(width: 30, height: 3).position(x: 45, y: 161)
            if launch {
                Image(systemName: "chevron.left").font(.system(size: 10, weight: .bold)).position(x: 15, y: 26)
                Text(L10n.text("云端起飞", "Liftoff"))
                    .font(.system(size: 12, weight: .bold)).position(x: 45, y: 123)
                Text(L10n.text("起飞", "Fly"))
                    .font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                    .frame(width: 67, height: 19).background(violet, in: Capsule())
                    .scaleEffect(1 - press * 0.12).position(x: 45, y: 143)
            } else {
                Text(L10n.text("机库", "Hangar"))
                    .font(.system(size: 13, weight: .heavy))
                    .frame(width: 69, alignment: .leading).position(x: 45, y: 26)
                HStack(spacing: 9) {
                    ForEach([Color.blue, .orange, .gray.opacity(0.4)], id: \.self) { color in
                        Circle().fill(color).frame(width: 12, height: 12)
                    }
                }.position(x: 45, y: 132)
            }
            ZStack {
                ink
                if launch {
                    LinearGradient(
                        colors: [.indigo, .blue, Color(red: 1, green: 0.69, blue: 0.60)],
                        startPoint: .top, endPoint: .bottom
                    ).opacity(0.5 + ready * 0.5)
                }
                OnboardingPlane(progress: 1).frame(width: 72, height: 46)
                    .rotationEffect(.degrees(launch ? -12 * ready : 0))
            }
            .frame(width: 74, height: 74)
            .clipShape(RoundedRectangle(cornerRadius: 7))
            .position(x: 45, y: 75)
        }
        .frame(width: 90, height: 169)
    }

    private var annotation: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 308, y: 121))
                path.addQuadCurve(to: CGPoint(x: 253, y: 161), control: CGPoint(x: 302, y: 159))
                path.move(to: CGPoint(x: 263, y: 151))
                path.addLine(to: CGPoint(x: 253, y: 161))
                path.addLine(to: CGPoint(x: 265, y: 168))
            }
            .stroke(ink, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
            Text(L10n.text("周六\n试飞！", "Fly it\nthis Sat"))
                .font(.system(size: 16, weight: .bold, design: .rounded))
                .foregroundStyle(Color(red: 0.37, green: 0.22, blue: 0.03))
                .multilineTextAlignment(.center)
                .frame(width: 78, height: 69)
                .background(Color(red: 1, green: 0.87, blue: 0.42))
                .shadow(color: .black.opacity(0.15), radius: 3, y: 3)
                .rotationEffect(.degrees(7))
                .position(x: 302, y: 73)
        }
    }
}

/// Each check lands when the pointer reaches its row, including in a paused preview.
struct OnboardingFlightNotes: View {
    let progress: Double

    private let gold = Color(red: 1, green: 0.65, blue: 0.02)
    private static let beats = [0.20, 0.50, 0.80]

    static func target(_ progress: Double) -> CGPoint {
        let steps = beats.dropFirst().reduce(0.0) { result, time in
            result + flightEase(progress, time - 0.18, time - 0.03)
        }
        return CGPoint(x: 116, y: 82 + 44 * steps)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            VStack(alignment: .leading, spacing: 0) {
                Text(L10n.text("飞机规格", "Plane specs"))
                    .font(.system(size: 27, weight: .bold))
                    .padding(.leading, 18)
                    .frame(height: 60)
                row(0, L10n.text("高机翼", "High wing"))
                row(1, L10n.text("跳伞舱门", "Jump door"))
                row(2, L10n.text("蓝金涂装", "Blue & gold"))
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: 360, height: 206)
        .foregroundStyle(Color(white: 0.12))
        .background(.white)
    }

    private func row(_ index: Int, _ title: String) -> some View {
        let time = Self.beats[index]
        let highlight = flightEase(progress, time - 0.10, time) - flightEase(progress, time + 0.05, time + 0.18)
        let checked = progress >= time
        return HStack(spacing: 14) {
            ZStack {
                Circle().strokeBorder(Color(white: 0.78), lineWidth: 2)
                if checked {
                    Circle().fill(gold)
                    Image(systemName: "checkmark")
                        .font(.system(size: 14, weight: .black)).foregroundStyle(.white)
                }
            }
            .frame(width: 23, height: 23)
            Text(title).font(.system(size: 18, weight: .medium))
        }
        .padding(.leading, 9)
        .frame(maxWidth: .infinity, minHeight: 39, alignment: .leading)
        .background(gold.opacity(highlight * 0.19), in: RoundedRectangle(cornerRadius: 6))
        .padding(.horizontal, 10)
        .frame(height: 44)
    }

    private var sidebar: some View {
        VStack(spacing: 8) {
            ForEach(0..<4) { index in
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().frame(width: 48, height: 4)
                    Capsule().frame(width: 38, height: 3)
                    Capsule().frame(width: 30, height: 3)
                }
                .foregroundStyle(.black.opacity(index == 0 ? 0.34 : 0.15))
                .frame(width: 68, height: 37)
                .background(gold.opacity(index == 0 ? 0.43 : 0), in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .frame(width: 86, height: 206)
        .background(Color(white: 0.966))
        .overlay(alignment: .trailing) { Color.black.opacity(0.07).frame(width: 1) }
    }
}
