import AppKit
import OpenHootContracts
import OpenHootPresentation
import SwiftUI

/// Where a capture's bars, words and task stand on Home's stage, from its top. They keep these
/// places from the first second to the last, so the page never moves while someone speaks.
struct LiveStageLayout: Equatable {
    let font: CGFloat
    let line: CGFloat
    let wave: CGFloat
    let words: CGFloat
    /// A line ends here even in a wide window: short lines are read at a glance.
    let measure: CGFloat

    /// A short stage brings them closer together.
    init(stageHeight: CGFloat) {
        let short = stageHeight < 220
        font = short ? 17 : 22
        line = short ? 26 : 34
        wave = short ? 2 : 18
        words = short ? 76 : 118
        measure = short ? 525 : 680
    }

    /// The bars' place in a stage that is as wide as the window.
    func wave(in stage: CGRect, side: CGFloat) -> CGRect {
        CGRect(
            x: stage.minX + side, y: stage.minY + wave, width: max(0, stage.width - 2 * side),
            height: CaptureWave.height)
    }
}

/// The newest two lines of what is being said, under the bars. A new line comes in from below and
/// moves the others up.
struct LiveWords: View {
    struct Sentence: Equatable {
        /// Its place in the whole transcript, which it keeps when it is confirmed.
        let index: Int
        let text: String
        /// Still being revised, and lighter for it.
        let provisional: Bool
    }

    struct Line: Equatable, Identifiable {
        struct ID: Hashable { let sentence, line: Int }
        let id: ID
        let text: String
        let provisional: Bool
    }

    let sentences: [Sentence]
    let layout: LiveStageLayout
    let width: CGFloat

    static let shown = 2
    /// Two more than show, for the lines that are just leaving. No sentence is shorter than a line.
    static let kept = 4

    @ReduceMotion private var reduceMotion
    /// How many lines the text still has to move up.
    @State private var behind = 0.0

    var body: some View {
        let lines = Self.lines(sentences, size: layout.font, width: min(width, layout.measure))
        ZStack(alignment: .topLeading) {
            ForEach(Array(lines.enumerated()), id: \.element.id) { row, line in
                let place = Double(row - max(0, lines.count - Self.shown)) + behind
                Text(line.text).foregroundStyle(line.provisional ? MainTheme.muted : MainTheme.text)
                    .fixedSize().frame(height: layout.line)
                    // The line above the two fades as it leaves, and the newest as it comes.
                    .opacity(min(1, max(0, 1 + place), max(0, Double(Self.shown) - place)))
                    .offset(y: place * layout.line)
                    .accessibilityHidden(row < lines.count - Self.shown)
            }
        }
        .font(.system(size: layout.font, weight: .medium)).tracking(Self.tracking)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: Double(Self.shown) * layout.line, alignment: .top)
        .clipped()
        .onChange(of: lines.map(\.id)) { before, after in
            guard !reduceMotion else { return }
            let moved = Self.rows(from: before, to: after)
            guard moved > 0 else { return }
            behind = min(Double(Self.shown), behind + Double(moved))
            withAnimation(.easeOut(duration: 0.4)) { behind = 0 }
        }
        .accessibilityElement(children: .combine)
    }

    /// How many rows the last line moves up when others follow it.
    static func rows(from before: [Line.ID], to after: [Line.ID]) -> Int {
        guard before.count >= shown, let last = before.last else { return 0 }
        guard let now = after.lastIndex(of: last) else { return 0 }
        return max(0, after.count - 1 - now)
    }

    private static let tracking: CGFloat = -0.2

    /// The last few lines, each sentence starting its own. Lines are broken here rather than by
    /// Text, so each one can move.
    static func lines(_ sentences: [Sentence], size: CGFloat, width: CGFloat) -> [Line] {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: .medium), .kern: tracking,
        ]
        return sentences.suffix(kept).flatMap { sentence -> [Line] in
            let text = sentence.text.split(whereSeparator: \.isNewline).joined(separator: " ") as NSString
            let typesetter = CTTypesetterCreateWithAttributedString(
                NSAttributedString(string: text as String, attributes: attributes))
            var lines: [Line] = []
            var start = 0
            while start < text.length {
                let count = max(1, CTTypesetterSuggestLineBreak(typesetter, start, Double(max(1, width))))
                let line = text.substring(with: NSRange(location: start, length: min(count, text.length - start)))
                lines.append(
                    Line(
                        id: .init(sentence: sentence.index, line: lines.count),
                        text: line.trimmingCharacters(in: .whitespaces), provisional: sentence.provisional))
                start += count
            }
            return lines
        }
        .suffix(kept)
    }
}

/// The newest task the words have started, in one line. Opens it on the tasks page.
struct LiveTaskLine: View {
    let task: TaskSnapshot
    let open: () -> Void

    var body: some View {
        let look = TaskStatusLook(task: task)
        Button(action: open) {
            HStack(spacing: 8) {
                Image(systemName: look.symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(look.tone)
                Text(task.title).lineLimit(1).foregroundStyle(MainTheme.muted)
                Text(look.word).fontWeight(.semibold).foregroundStyle(look.tone).fixedSize()
            }
            .font(.system(size: 13)).frame(height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
