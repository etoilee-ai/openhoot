import AppKit
import CoreText
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The shape's own colours. It stays dark over any window.
enum DictationBarColor {
    static let body = Color(red: 0x11 / 255, green: 0x12 / 255, blue: 0x14 / 255)
    static let quiet = Color(red: 0xa3 / 255, green: 0xa9 / 255, blue: 0xb4 / 255)
    static let edge = Color.white.opacity(0.14)
    /// Words that may still change.
    static let loose = Color.white.opacity(0.55)
}

/// One row: bars, words, the length of the recording and buttons, as far as each is there.
struct DictationPill: View {
    let look: DictationBarLook
    let bars: DictationBarMeter
    let meter: LevelMeter
    let assistant: Bool
    let press: (DictationBarLook.Press) -> Void

    private var trailing: CGFloat { look.buttons ? 6 : look.action == nil ? 16 : 4 }

    var body: some View {
        DictationPillFrame {
            HStack(spacing: 8) {
                if let motion = look.bars {
                    DictationMeterView(bars: bars, meter: meter, motion: motion, assistant: assistant)
                        .transition(.opacity.animation(.linear(duration: 0.08)))
                }
                if let words = look.words {
                    Text(words).font(.system(size: 13, weight: .medium)).foregroundStyle(.white).lineLimit(1)
                        .accessibilityHidden(true).id(words).transition(.dictationWords)
                }
                if let clock = look.clock {
                    Text(clock).font(.system(size: 13, weight: .medium)).monospacedDigit().foregroundStyle(.white)
                        .contentTransition(.identity).fixedSize().accessibilityHidden(true).transition(.dictationWords)
                }
                if look.buttons { DictationRecordingButtons(press: press) }
                if let action = look.action {
                    Button(action.title) { press(.action(action)) }
                        .buttonStyle(DictationBarButtonStyle())
                        .accessibilityIdentifier(action == .undo ? "dictation-undo" : "dictation-view-changes")
                        .transition(.dictationWords)
                }
                if look.ticked { DictationTick() }
            }
            .padding(.leading, 16).padding(.trailing, trailing)
        }
    }
}

/// As wide as its row, rounded up to an even number so that the middle stays on a whole point.
struct DictationPillFrame: Layout {
    static let height: CGFloat = 34
    static let widths: ClosedRange<CGFloat> = 108...320

    static func width(_ content: CGFloat) -> CGFloat {
        min(widths.upperBound, max(widths.lowerBound, (content / 2).rounded(.up) * 2))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: Self.width(subviews[0].sizeThatFits(.unspecified).width), height: Self.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews[0].place(
            at: CGPoint(x: bounds.midX, y: bounds.midY), anchor: .center, proposal: ProposedViewSize(bounds.size))
    }
}

/// The last words at the bottom of the screen, over the same row of bars.
struct DictationPanel: View {
    static let width: CGFloat = 320
    static let textWidth = width - 28
    static let lineHeight: CGFloat = 20
    let look: DictationBarLook
    let lines: [DictationLines.Line]
    let bars: DictationBarMeter
    let meter: LevelMeter
    let assistant: Bool
    let press: (DictationBarLook.Press) -> Void

    static func lines(firm: String, loose: String) -> [DictationLines.Line] {
        DictationLines.wrap(firm: firm, loose: loose, size: 14, width: textWidth, last: 3)
    }

    var body: some View {
        VStack(spacing: 0) {
            DictationPanelText(lines: lines).equatable()
            HStack(spacing: 8) {
                if let motion = look.bars {
                    DictationMeterView(bars: bars, meter: meter, motion: motion, assistant: assistant)
                }
                if let words = look.words {
                    Text(words).font(.system(size: 13)).foregroundStyle(DictationBarColor.quiet).lineLimit(1)
                        .accessibilityHidden(true).transition(.dictationWords)
                }
                Spacer(minLength: 0)
                if let clock = look.clock {
                    Text(clock).font(.system(size: 13)).monospacedDigit().foregroundStyle(DictationBarColor.quiet)
                        .contentTransition(.identity).fixedSize().accessibilityHidden(true)
                }
                if look.buttons { DictationRecordingButtons(press: press) }
            }
            .padding(.leading, 16).padding(.trailing, look.buttons ? 4 : 14).frame(height: 30)
        }
        .frame(width: Self.width)
    }
}

/// Up to three lines with the newest at the bottom. The panel only grows while someone speaks.
private struct DictationPanelText: View, Equatable {
    let lines: [DictationLines.Line]
    @State private var tallest = 1

    nonisolated static func == (one: Self, other: Self) -> Bool { one.lines == other.lines }

    var body: some View {
        let shown = max(tallest, lines.count)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
                (Text(verbatim: line.firm) + Text(verbatim: line.loose).foregroundStyle(DictationBarColor.loose))
                    .font(.system(size: 14)).foregroundStyle(.white).lineLimit(1)
                    .contentTransition(.identity).frame(height: DictationPanel.lineHeight)
                    .transition(.dictationWords)
            }
        }
        .frame(
            width: DictationPanel.textWidth, height: DictationPanel.lineHeight * CGFloat(shown),
            alignment: .bottomLeading
        )
        .clipped().padding(.top, 8).accessibilityHidden(true)
        .onChange(of: lines.count, initial: true) { tallest = max(tallest, lines.count) }
    }
}

/// Text broken where it is drawn, so that only its last lines need to be shown.
enum DictationLines {
    struct Line: Equatable, Identifiable {
        let id: Int
        let firm: String
        let loose: String
    }

    /// Longer text is laid out from here on; what is above has long left the screen.
    private static let part = 1_000

    static func wrap(firm: String, loose: String, size: CGFloat, width: CGFloat, last: Int) -> [Line] {
        let said = firm + loose
        let text = said as NSString
        var start = max(0, text.length / part - 1) * part
        if start > 0 { start = text.rangeOfComposedCharacterSequence(at: start).location }
        let settled = firm.utf16.count
        let typesetter = CTTypesetterCreateWithAttributedString(
            NSAttributedString(
                string: text.substring(from: start), attributes: [.font: NSFont.systemFont(ofSize: size)]))
        var lines: [Line] = []
        var position = start
        while position < text.length {
            let length = max(1, CTTypesetterSuggestLineBreak(typesetter, position - start, Double(width)))
            let end = min(text.length, position + length)
            let split = min(end, max(position, settled))
            func piece(_ from: Int, _ to: Int) -> String {
                text.substring(with: NSRange(location: from, length: to - from))
            }
            var (firm, loose) = (piece(position, split), piece(split, end))
            // The space or line break a line ends with takes no room.
            while loose.last?.isWhitespace == true { loose.removeLast() }
            while loose.isEmpty, firm.last?.isWhitespace == true { firm.removeLast() }
            lines.append(Line(id: start + lines.count, firm: firm, loose: loose))
            position = end
        }
        return lines.suffix(last)
    }
}

/// ✕ and ✓, only while recording and under the pointer.
struct DictationRecordingButtons: View {
    let press: (DictationBarLook.Press) -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button {
                press(.cancel)
            } label: {
                Path { path in
                    path.move(to: CGPoint(x: 1, y: 1))
                    path.addLine(to: CGPoint(x: 7, y: 7))
                    path.move(to: CGPoint(x: 7, y: 1))
                    path.addLine(to: CGPoint(x: 1, y: 7))
                }
                .stroke(style: StrokeStyle(lineWidth: 1.4, lineCap: .round)).frame(width: 8, height: 8)
            }
            .buttonStyle(DictationBarButtonStyle(square: true, quiet: true))
            .help(L10n.text("取消（Esc）", "Cancel (esc)"))
            .accessibilityLabel(L10n.text("取消", "Cancel")).accessibilityIdentifier("dictation-cancel")
            Button {
                press(.done)
            } label: {
                Path { path in
                    path.move(to: CGPoint(x: 1.2, y: 5))
                    path.addLine(to: CGPoint(x: 4, y: 7.8))
                    path.addLine(to: CGPoint(x: 9.8, y: 1.2))
                }
                .stroke(style: StrokeStyle(lineWidth: 1.7, lineCap: .round, lineJoin: .round))
                .frame(width: 11, height: 9)
            }
            .buttonStyle(DictationBarButtonStyle(square: true))
            .help(L10n.text("说完了", "Done"))
            .accessibilityLabel(L10n.text("说完了", "Done")).accessibilityIdentifier("dictation-done")
        }
        .transition(.opacity.animation(.linear(duration: 0.12)))
    }
}

struct DictationBarButtonStyle: ButtonStyle {
    var square = false
    var quiet = false
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
            .foregroundStyle(quiet && !hovering ? DictationBarColor.quiet : .white)
            .padding(.horizontal, square ? 0 : 9)
            .frame(width: square ? 22 : nil, height: square ? 22 : 26)
            .background(
                .white.opacity(hovering && enabled ? 0.18 : square ? 0.12 : 0.14), in: RoundedRectangle(cornerRadius: 2)
            )
            .contentShape(Rectangle())
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.7 : 1)
            .onHover { hovering = $0 }
    }
}

/// The bars gather to the middle and a tick draws itself.
struct DictationTick: View {
    @ReduceMotion private var reduceMotion
    @State private var drawn = false

    var body: some View {
        let done = drawn || reduceMotion
        ZStack {
            HStack(spacing: done ? -2 : 3) {
                ForEach(0..<DictationBarMeter.count, id: \.self) { _ in Circle().frame(width: 2, height: 2) }
            }
            .animation(.spring(response: 0.22, dampingFraction: 0.90), value: done)
            .opacity(done ? 0 : 0.9).animation(.linear(duration: 0.10).delay(0.04), value: done)
            Path { path in
                path.move(to: CGPoint(x: 4.2, y: 9.6))
                path.addLine(to: CGPoint(x: 7.6, y: 12.8))
                path.addLine(to: CGPoint(x: 13.8, y: 5.6))
            }
            .trim(from: 0, to: done ? 1 : 0)
            .stroke(style: StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round))
            .frame(width: 18, height: 18)
            .animation(.easeOut(duration: 0.18).delay(0.04), value: done)
        }
        .foregroundStyle(.white).frame(width: 18, height: 18).accessibilityHidden(true)
        .onAppear { drawn = true }
    }
}

extension AnyTransition {
    /// Words that make room for others in the same place: the old ones go first.
    static var dictationWords: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.linear(duration: 0.10).delay(0.10)),
            removal: .opacity.animation(.linear(duration: 0.08)))
    }

    /// Between the row, the panel and the card the shape changes its size in between.
    static var dictationPart: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.easeInOut(duration: 0.12).delay(0.20)),
            removal: .opacity.animation(.easeInOut(duration: 0.10)))
    }
}
