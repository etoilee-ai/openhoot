import OpenHootDesktop
import OpenHootInterface
import SwiftUI

/// Show the configured shortcut and light it up during practice.
struct ShortcutKeyboard: View {
    let binding: CaptureShortcut
    let pressed: Bool
    @ReduceMotion private var reduceMotion

    private static let canvas = CGSize(width: 528, height: 440)
    private static let pitch: CGFloat = 68
    private static let cap: CGFloat = 60
    private static let origin: CGFloat = 98

    var body: some View {
        GeometryReader { proxy in
            let scale = min(proxy.size.width / Self.canvas.width, proxy.size.height / Self.canvas.height)
            keyboard
                .frame(width: Self.canvas.width, height: Self.canvas.height)
                .scaleEffect(scale)
                .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(
            binding.title.text + " " + (pressed ? L10n.text("已按下", "Pressed") : L10n.text("已松开", "Released"))
        )
        .accessibilityIdentifier("onboarding.keyboard")
    }

    @ViewBuilder private var keyboard: some View {
        switch binding.physical {
        case .mouseButton, .mouseDoubleTap:
            face(active: true, width: 246, height: 94)
                .overlay {
                    Label(binding.title.text, systemImage: "computermouse")
                        .font(.system(size: 30, weight: .medium))
                        .foregroundStyle(pressed ? Color.white : .black)
                        .lineLimit(1).minimumScaleFactor(0.7).padding(.horizontal, 12)
                }
        case .modifierTap(let code), .modifierDoubleTap(let code):
            let right = ModifierKey.isRight(code)
            let modifier = ModifierKey.modifier(of: code)
            let sign: CGFloat = right ? -1 : 1
            let edge = right ? Self.canvas.width - Self.origin : Self.origin
            ZStack(alignment: .topLeading) {
                base.offset(x: right ? -56 : 56)
                ForEach(0..<3, id: \.self) { row in
                    let units: CGFloat = [1.5, 1.75, right ? 2.75 : 2.25][row]
                    let y: CGFloat = 118 + CGFloat(row) * Self.pitch
                    let shift = row == 2 && modifier == .shift
                    cap(units: units, target: shift ? .shift : nil, right: right)
                        .position(x: edge + sign * (units - 1) * Self.pitch / 2, y: y)
                        .zIndex(shift ? 1 : 0)
                    ForEach(0..<6, id: \.self) { column in
                        cap().position(
                            x: edge + sign * (units + CGFloat(column)) * Self.pitch, y: y)
                    }
                }
                bottomRow(right: right, modifier: modifier)
            }
            .frame(width: Self.canvas.width, height: Self.canvas.height, alignment: .topLeading)
            .mask {
                LinearGradient(
                    stops: [.init(color: .black.opacity(0.24), location: 0), .init(color: .black, location: 0.21)],
                    startPoint: right ? .leading : .trailing, endPoint: right ? .trailing : .leading)
            }
        case .combination(let code, let modifiers), .combinationDoubleTap(let code, let modifiers):
            // A chord may span the entire keyboard. Show the keycaps together in macOS order.
            let key = CaptureShortcut.combination(keyCode: code, modifiers: []).title.text
            let parts =
                [ShortcutModifiers.control, .option, .shift, .command, .function]
                .filter { modifiers.contains($0) }.map { $0.symbols.trimmingCharacters(in: .whitespaces) } + [key]
            HStack(spacing: 12) {
                ForEach(parts.indices, id: \.self) { index in
                    let part = parts[index]
                    face(active: true, width: part.count > 2 ? 118 : 78, height: 78)
                        .overlay {
                            Text(part).font(.system(size: 30, weight: .medium))
                                .foregroundStyle(pressed ? Color.white : .black)
                                .lineLimit(1).minimumScaleFactor(0.45).padding(.horizontal, 6)
                        }
                }
            }
            .scaleEffect(min(1.25, 440 / (CGFloat(parts.count) * 90 + (key.count > 2 ? 40 : 0))))
        }
    }

    private var base: some View {
        RoundedRectangle(cornerRadius: 23, style: .continuous)
            .fill(LinearGradient(colors: [.white, Color(white: 0.92)], startPoint: .top, endPoint: .bottom))
            .frame(width: Self.canvas.width, height: 288)
            .shadow(color: Color(red: 0.13, green: 0.23, blue: 0.38).opacity(0.16), radius: 24, y: 20)
            .offset(y: 76)
    }

    /// The inverted T sits next to right Option. A keyboard with right Control has a different end.
    @ViewBuilder private func bottomRow(right: Bool, modifier: ShortcutModifiers?) -> some View {
        let arrows = right && modifier != .control
        let keys: [ShortcutModifiers] =
            right
            ? (arrows ? [.option, .command] : [.control, .option, .command])
            : [.function, .control, .option, .command]
        let sign: CGFloat = right ? -1 : 1
        let edge = right ? Self.canvas.width - Self.origin : Self.origin
        let start = edge + sign * (arrows ? 3 * Self.pitch : 0)
        let y: CGFloat = 322
        if arrows {
            ForEach(0..<4, id: \.self) { index in
                let name = ["right", "down", "left", "up"][index]
                face(active: false, width: Self.cap, height: 28)
                    .overlay {
                        Image(systemName: "arrow." + name)
                            .font(.system(size: 13, weight: .medium))
                            .foregroundStyle(.black.opacity(0.32))
                    }
                    .position(x: edge - CGFloat(index == 3 ? 1 : index) * Self.pitch, y: y + (index == 3 ? -16 : 16))
            }
        }
        ForEach(keys.indices, id: \.self) { index in
            let key = keys[index]
            let command = key == .command
            cap(units: command ? 1.25 : 1, target: key == modifier ? key : nil, right: right)
                .position(x: start + sign * (CGFloat(index) + (command ? 0.125 : 0)) * Self.pitch, y: y)
                .zIndex(key == modifier ? 2 : 0)
        }
        cap(units: 5)
            .position(x: start + sign * (CGFloat(keys.count) + 2.25) * Self.pitch, y: y)
    }

    private func cap(units: CGFloat = 1, target: ShortcutModifiers? = nil, right: Bool = false) -> some View {
        let active = target != nil
        let extra: CGFloat = active ? 12 : 0
        return face(active: active, width: units * Self.pitch - 8 + extra, height: Self.cap + extra)
            .overlay {
                if let target {
                    let function = target == .function
                    VStack(alignment: right ? .leading : .trailing, spacing: 0) {
                        Text(function ? "fn" : target.symbols)
                            .font(.system(size: function ? 21 : 26, weight: .medium))
                        Spacer(minLength: 0)
                        if function {
                            Image(systemName: "globe").font(.system(size: 20, weight: .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                        } else {
                            Text(name(for: target)).font(.system(size: 14, weight: .medium))
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: right ? .leading : .trailing)
                    .padding(10)
                    .foregroundStyle(pressed ? Color.white : Color(red: 0.07, green: 0.10, blue: 0.18))
                }
            }
            .offset(y: active && target != .shift ? 7 : 0)
            .scaleEffect(active && pressed && !reduceMotion ? 0.95 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: pressed ? 0.06 : 0.16), value: pressed)
    }

    private func name(for modifier: ShortcutModifiers) -> String {
        switch modifier {
        case .control: "control"
        case .option: "option"
        case .command: "command"
        case .shift: "shift"
        default: "fn"
        }
    }

    private func face(active: Bool, width: CGFloat, height: CGFloat) -> some View {
        let lit = active && pressed
        let shape = RoundedRectangle(cornerRadius: active ? 13 : 9, style: .continuous)
        let blue = Color(red: 0.10, green: 0.39, blue: 1)
        return
            shape
            .fill(
                LinearGradient(
                    colors: lit
                        ? [Color(red: 0.30, green: 0.63, blue: 1), blue] : [.white, Color(white: active ? 1 : 0.965)],
                    startPoint: .top, endPoint: .bottom)
            )
            .overlay {
                shape.strokeBorder(
                    lit ? Color.white.opacity(0.93) : .black.opacity(active ? 0.9 : 0.16),
                    lineWidth: active ? 2 : 0.9)
            }
            .frame(width: width, height: height)
            .shadow(color: lit ? blue : .black.opacity(active ? 0.18 : 0.12), radius: active ? 9 : 1, y: active ? 6 : 1)
            .shadow(color: lit ? blue.opacity(0.72) : .clear, radius: 23)
    }
}
