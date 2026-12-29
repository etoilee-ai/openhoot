import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// What changed between the words as spoken and the text that was typed: removed words struck
/// through, added ones underlined. A rewrite shows both texts instead.
struct DictationChangesCard: View {
    static let width: CGFloat = 440
    static let tallest: CGFloat = 340
    private static let head: CGFloat = 44
    private static let foot: CGFloat = 52
    let changes: DictationChanges
    let spoken: String
    let restorable: Bool
    let actions: DictationBarController.Actions
    let close: () -> Void
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(changes.title).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Button("esc ×", action: close).buttonStyle(CloseStyle())
                    .accessibilityLabel(L10n.text("关闭", "Close")).accessibilityIdentifier("dictation-close-changes")
            }
            .padding(.horizontal, 14).frame(height: Self.head)
            // Only a text that is too long for the card scrolls.
            AtMost(height: Self.tallest - Self.head - Self.foot) {
                ViewThatFits(in: .vertical) {
                    text
                    ScrollView { text }
                }
            }
            HStack(spacing: 8) {
                Button(L10n.text("换回原话", "Use as spoken"), action: actions.useAsSpoken)
                    .disabled(!restorable).accessibilityIdentifier("dictation-use-as-spoken")
                    .help(L10n.text("撤销粘贴，放入你说的原话", "Undo the paste and insert exactly what you said"))
                Button(copied ? L10n.text("已复制", "Copied") : L10n.text("复制原话", "Copy as spoken")) {
                    copied = actions.copyAsSpoken()
                }
                .accessibilityIdentifier("dictation-copy-as-spoken").copyConfirmation($copied)
            }
            .buttonStyle(DictationBarButtonStyle())
            .padding(.horizontal, 14).frame(height: Self.foot)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .top) { Rectangle().fill(.white.opacity(0.1)).frame(height: 1) }
        }
        .frame(width: Self.width)
    }

    @ViewBuilder private var text: some View {
        Group {
            if changes.rewritten {
                VStack(alignment: .leading, spacing: 12) {
                    block(L10n.text("原话", "As spoken"), spoken)
                    block(L10n.text("润色后", "Polished"), changes.typed)
                }
            } else {
                words(changes.marked)
            }
        }
        .padding(.horizontal, 14).padding(.bottom, 14).frame(maxWidth: .infinity, alignment: .leading)
    }

    private func block(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 12)).foregroundStyle(DictationBarColor.quiet).frame(height: 18)
            words(AttributedString(text))
        }
    }

    /// 14 on lines 22 apart.
    private func words(_ text: AttributedString) -> some View {
        Text(text).font(.system(size: 14)).lineSpacing(5).foregroundStyle(.white).padding(.vertical, 2.5)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// As high as its content up to a limit. A frame with only a largest height takes all of it.
    private struct AtMost: Layout {
        let height: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let size = subviews[0].sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
            return CGSize(width: size.width, height: min(size.height, height))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
        }
    }

    private struct CloseStyle: ButtonStyle {
        @State private var hovering = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label.font(.system(size: 12)).foregroundStyle(hovering ? .white : DictationBarColor.quiet)
                .frame(height: 24).contentShape(Rectangle().inset(by: -6))
                .opacity(configuration.isPressed ? 0.7 : 1).onHover { hovering = $0 }
        }
    }
}

extension DictationChanges {
    var title: String {
        if rewritten { return L10n.text("原话和润色后", "As spoken and polished") }
        if count == 0 { return L10n.text("只改了标点", "Punctuation only") }
        return L10n.text("改了 \(count) 处", count == 1 ? "1 change" : "\(count) changes")
    }

    var typed: String { parts.filter { $0.kind != .removed }.map(\.text).joined() }

    /// One text with the marks in it. A mark covers words, not the spaces around them.
    var marked: AttributedString {
        var text = AttributedString()
        for (index, part) in parts.enumerated() {
            guard part.kind != .same else {
                text += AttributedString(part.text)
                continue
            }
            let spaces = part.text.reversed().prefix(while: \.isWhitespace).count
            var words = AttributedString(String(part.text.dropLast(spaces)))
            if part.kind == .removed {
                words.strikethroughStyle = .single
                words.foregroundColor = DictationBarColor.quiet
            } else {
                words.underlineStyle = .single
            }
            text += words
            text += AttributedString(String(part.text.suffix(spaces)))
            // A word taken from the end of the text has no space after it.
            if part.kind == .removed, spaces == 0, part.text.last?.isASCII == true, index + 1 < parts.count,
                parts[index + 1].kind == .added
            {
                text += AttributedString(" ")
            }
        }
        return text
    }
}
