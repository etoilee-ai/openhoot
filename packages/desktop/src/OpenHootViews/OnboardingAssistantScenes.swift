import OpenHootInterface
import SwiftUI

/// A single playhead controls the voice prompt, all six windows and the pointer.
/// Coordinates are expressed in the stage's logical points before the final resize.
struct FlightSequence {
    static let size = CGSize(width: 544, height: 444)
    static let duration = 14.4
    static let still = 5.98

    let time: Double
    init(_ elapsed: Double) {
        time = max(0, elapsed).truncatingRemainder(dividingBy: Self.duration)
    }

    enum Window: Int, CaseIterable {
        case notes, studio, board, calendar, video, sheet

        var angle: Double {
            switch self {
            case .notes: 122
            case .studio: 62
            case .board: 182
            case .calendar: 242
            case .video: 2
            case .sheet: 302
            }
        }

        var action: ClosedRange<Double> {
            switch self {
            case .notes: 3.45...4.47
            case .studio: 4.83...6.04
            case .board: 6.43...7.35
            case .calendar: 7.71...8.63
            case .video: 9.07...10.6
            case .sheet: 11.03...12.96
            }
        }

        var title: String {
            switch self {
            case .notes: L10n.text("备忘录", "Notes")
            case .studio: L10n.text("飞机设计", "Plane Studio")
            case .board: L10n.text("云端起飞 · 界面原型", "Liftoff · Game Flow")
            case .calendar: L10n.text("日历", "Calendar")
            case .video: L10n.text("云端起飞 · 预告片", "Liftoff · Trailer")
            case .sheet: L10n.text("云端起飞 · 玩家", "Liftoff · Players")
            }
        }

        @MainActor func target(_ p: Double) -> CGPoint {
            switch self {
            case .notes: return OnboardingFlightNotes.target(p)
            case .studio:
                let slide = ease((p - 0.21) / 0.24)
                return CGPoint(x: 25 + 308 * slide, y: 57 + 20 * slide + 34 * ease((p - 0.53) / 0.24))
            case .board: return OnboardingFlightBoard.target(p)
            case .calendar: return OnboardingFlightCalendar.target(p)
            case .video: return OnboardingVideoEditor.target(p)
            case .sheet: return OnboardingFlightSheet.target(p)
            }
        }
    }

    struct Placement {
        let center: CGPoint
        let angle: Double
        let scale: CGFloat
        let depth: Double
        let opacity: Double
        let progress: Double

        func project(_ point: CGPoint) -> CGPoint {
            // 360 × 206 of content plus a 34-point title bar, rotated around the window center.
            let x = (point.x - 180) * scale
            let y = (point.y - 86) * scale
            return CGPoint(x: center.x + x * cos(angle) - y * sin(angle), y: center.y + x * sin(angle) + y * cos(angle))
        }
    }

    func placement(_ window: Window) -> Placement {
        let interval = window.action
        let progress = unit((time - interval.lowerBound) / (interval.upperBound - interval.lowerBound))
        let focus =
            ease((time - interval.lowerBound + 0.34) / 0.42)
            * (1 - ease((time - interval.upperBound + 0.02) / 0.4))
        let stagger = Double(window.rawValue) * 0.043
        let fan = ease((time - 2.22 - stagger) / 0.78) * (1 - ease((time - 13.46 - stagger) / 0.62))
        let theta = (window.angle + 9.7 * (time - 3.06) - 16 * (1 - fan)) * .pi / 180
        let depth = (1 + sin(theta)) / 2
        let x = 272 + cos(theta) * 201 * fan * (1 - 0.60 * focus)
        let y = 218 + sin(theta) * 147 * fan * (1 - 0.58 * focus)
        let width = 107 + 24 * depth
        return Placement(
            center: CGPoint(x: x, y: y),
            angle: -cos(theta) * 0.105 * (1 - focus),
            scale: (width + (224 - width) * focus) * (0.18 + 0.82 * fan) / 360,
            depth: depth + 2 * focus, opacity: min(1, fan * 2), progress: progress)
    }

    @MainActor var cursor: CGPoint {
        var previous: CGPoint?
        var lastTime = 0.0
        for window in Window.allCases {
            let pose = placement(window)
            let point = pose.project(window.target(pose.progress))
            if time <= window.action.upperBound {
                guard let previous, time < window.action.lowerBound else { return point }
                let t = ease((time - lastTime) / (window.action.lowerBound - lastTime))
                return CGPoint(
                    x: previous.x + t * (point.x - previous.x),
                    y: previous.y + t * (point.y - previous.y) - sin(.pi * t) * 16)
            }
            previous = point
            lastTime = window.action.upperBound
        }
        return previous ?? .zero
    }

    var cursorOpacity: Double { ease((time - 3.14) / 0.23) * (1 - ease((time - 12.97) / 0.22)) }
    var promptOpacity: Double { 1 - ease((time - 1.93) / 0.42) + ease((time - 14) / 0.4) }
}

private func unit(_ x: Double) -> Double { min(1, max(0, x)) }
private func ease(_ x: Double) -> Double {
    let t = unit(x)
    return t * t * (3 - 2 * t)
}

struct OnboardingAssistantScenes: View {
    let frame: FlightSequence

    var body: some View {
        ZStack(alignment: .topLeading) {
            if frame.promptOpacity < 1 {
                ForEach(FlightSequence.Window.allCases, id: \.self) { app in
                    let placement = frame.placement(app)
                    FlightWindow(app: app, progress: placement.progress).equatable()
                        .scaleEffect(placement.scale)
                        .rotationEffect(.radians(placement.angle))
                        .opacity(placement.opacity)
                        .position(placement.center)
                        .zIndex(placement.depth)
                }
                if frame.cursorOpacity > 0 {
                    let point = frame.cursor
                    FlightCursor()
                        .scaleEffect(frame.cursorOpacity, anchor: .topLeading)
                        .opacity(frame.cursorOpacity)
                        .offset(x: point.x - 2, y: point.y - 2).zIndex(4)
                }
            }
            if frame.promptOpacity > 0 {
                ControlPrompt(time: frame.time)
                    .scaleEffect(x: 0.46 + 0.54 * frame.promptOpacity, y: 1.2 - 0.2 * frame.promptOpacity)
                    .blur(radius: (1 - frame.promptOpacity) * 5)
                    .opacity(frame.promptOpacity)
                    .position(x: 272, y: 218).zIndex(5)
            }
        }
        .frame(width: FlightSequence.size.width, height: FlightSequence.size.height)
        .foregroundStyle(.black)
        .environment(\.colorScheme, .light)
    }
}

/// Only the content being operated on needs to redraw as the windows move.
private struct FlightWindow: View, Equatable {
    let app: FlightSequence.Window
    let progress: Double

    var body: some View {
        let dark = app == .studio || app == .video
        let bar: Color =
            app == .sheet
            ? Color(red: 0.045, green: 0.39, blue: 0.26)
            : dark ? Color(white: 0.16) : Color(white: 0.98)
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                ForEach([Color.red, .orange, .green], id: \.self) { color in
                    Circle().fill(color).frame(width: 9, height: 9)
                }
                Spacer()
            }
            .padding(.horizontal, 13)
            .overlay(
                Text(app.title).font(.system(size: 15, weight: .medium))
                    .foregroundStyle(dark || app == .sheet ? Color.white : Color.black)
            )
            .frame(width: 360, height: 34).background(bar)
            .overlay(alignment: .bottom) { Color.black.opacity(0.08).frame(height: 1) }
            content.frame(width: 360, height: 206).clipped()
        }
        .frame(width: 360, height: 240)
        .background(.white)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.black.opacity(0.12), lineWidth: 1.2))
        .compositingGroup()
        .shadow(color: .black.opacity(0.08), radius: 5, y: 3)
        .shadow(color: Color(red: 0.13, green: 0.16, blue: 0.24).opacity(0.18), radius: 19, y: 12)
    }

    @ViewBuilder private var content: some View {
        switch app {
        case .notes: OnboardingFlightNotes(progress: progress)
        case .studio: OnboardingFlightStudio(progress: progress)
        case .board: OnboardingFlightBoard(progress: progress)
        case .calendar: OnboardingFlightCalendar(progress: progress)
        case .video: OnboardingVideoEditor(progress: progress)
        case .sheet: OnboardingFlightSheet(progress: progress)
        }
    }
}

/// A transient system-style arrow follows the same projection as each action target.
private struct FlightCursor: View {
    var body: some View {
        let arrow = Path { path in
            path.addLines([
                CGPoint(x: 2, y: 2), CGPoint(x: 3, y: 26), CGPoint(x: 9, y: 20),
                CGPoint(x: 14, y: 30), CGPoint(x: 19, y: 27), CGPoint(x: 14, y: 17), CGPoint(x: 23, y: 16),
            ])
            path.closeSubpath()
        }
        arrow.fill(.black)
            .overlay(arrow.stroke(.white, style: StrokeStyle(lineWidth: 2, lineJoin: .round)))
            .frame(width: 26, height: 32)
            .shadow(color: .black.opacity(0.3), radius: 2, y: 2)
    }
}

private struct ControlPrompt: View {
    let time: Double
    var body: some View {
        HStack(spacing: 16) {
            Text(L10n.text("操控电脑", "Control computer"))
                .font(.system(size: 21, weight: .medium, design: .rounded)).foregroundStyle(.black.opacity(0.71))
            Spacer()
            HStack(spacing: 4) {
                ForEach(0..<4, id: \.self) { bar in
                    let beat = sin(time * 11 + Double(bar) * 1.75)
                    Capsule().frame(width: 3, height: 6 + 9 * abs(beat))
                }
            }
            RoundedRectangle(cornerRadius: 2.2).frame(width: 13, height: 13).foregroundStyle(.white)
                .frame(width: 38, height: 38).background(.black, in: Circle())
        }.padding(.leading, 22).padding(.trailing, 9).frame(width: 338, height: 56)
            .background(
                LinearGradient(colors: [.white, Color(white: 0.94), .white], startPoint: .top, endPoint: .bottom),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(.white.opacity(0.94), lineWidth: 2))
            .shadow(color: .black.opacity(0.13), radius: 3, y: 1)
            .shadow(color: .black.opacity(0.15), radius: 20, y: 9)
    }
}
