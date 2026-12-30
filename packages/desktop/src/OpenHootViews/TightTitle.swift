import SwiftUI

/// Draws tightened letters whole. Negative tracking also narrows the space after the last letter,
/// and text is cut at its own width, so that letter would lose its right edge.
private struct WholeLetters: TextRenderer {
    let room: CGFloat

    var displayPadding: EdgeInsets { EdgeInsets(top: room, leading: room, bottom: room, trailing: room) }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for line in layout { context.draw(line) }
    }
}

extension View {
    /// Sets a large title's letters closer by `amount` points; its layout stays that of `tracking`.
    func tightened(by amount: CGFloat) -> some View {
        tracking(-amount).textRenderer(WholeLetters(room: amount * 2))
    }

    /// Starts a title on the page's edge: the bar of a T has almost no space before it, so a title
    /// that begins with one would stand out to the left of the others.
    func onPageEdge(_ title: String, size: CGFloat) -> some View {
        padding(.leading, title.hasPrefix("T") ? size * 0.025 : 0)
    }
}
