import AppKit
import OpenHootContracts
import SwiftUI

/// Home, Tasks and Records share a viewport-sized column. A card's or transcript's ideal width
/// must never determine the scroll view's width when a tab first appears.
struct HistoryScrollView<Content: View>: View {
    let state: MainWindowState
    /// The question the page ends with: a new one scrolls into sight.
    var question: TaskQuestionReference? = nil
    /// The space beside the column; without it, the page's own margins.
    var leading: CGFloat? = nil
    var trailing: CGFloat? = nil
    @ViewBuilder let content: () -> Content

    private static var contentID: String { "history-content" }

    var body: some View {
        GeometryReader { panel in
            let side = MainTheme.side(in: panel.size.width)
            let columnWidth = max(0, panel.size.width - (leading ?? side) - (trailing ?? side))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12, content: content)
                        .frame(width: columnWidth)
                        .padding(.leading, leading ?? side)
                        .padding(.bottom, MainTheme.pageBottom)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background { HistoryScrollBar() }
                        .id(Self.contentID)
                }
                .id(state.selection)
                .task(id: question) {
                    guard question != nil else { return }
                    try? await Task.sleep(for: .milliseconds(50))
                    if !Task.isCancelled { proxy.scrollTo(Self.contentID, anchor: .bottom) }
                }
                .task(id: state.highlightedSource) {
                    guard let source = state.highlightedSource,
                        state.selection == .home
                    else { return }
                    // Materialize the containing card before looking up its nested sentence.
                    proxy.scrollTo("current-transcript", anchor: .top)
                    try? await Task.sleep(for: .milliseconds(150))
                    guard !Task.isCancelled else { return }
                    proxy.scrollTo(source, anchor: .center)
                    try? await Task.sleep(for: .seconds(2.2))
                    if !Task.isCancelled { state.highlightedSource = nil }
                }
            }
        }
    }
}

/// Keep AppKit's hit area, dragging, accessibility and system visibility preference.
struct HistoryScrollBar: NSViewRepresentable {
    final class Marker: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let scroll = enclosingScrollView, !(scroll.verticalScroller is Thumb) else { return }
            scroll.verticalScroller = Thumb()
        }
    }

    final class Thumb: NSScroller {
        override class var isCompatibleWithOverlayScrollers: Bool { true }

        override func drawKnobSlot(in slotRect: NSRect, highlight: Bool) {}

        override func drawKnob() {
            let knob = rect(for: .knob)
            guard knob.height > 0 else { return }
            let width: CGFloat = 5
            let thumb = NSRect(x: knob.midX - width / 2, y: knob.minY, width: width, height: knob.height)
            NSColor.secondaryLabelColor.setFill()
            NSBezierPath(roundedRect: thumb, xRadius: width / 2, yRadius: width / 2).fill()
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }
    func updateNSView(_ nsView: Marker, context: Context) {}
}
