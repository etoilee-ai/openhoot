import AppKit
import SwiftUI

/// A click-through preview beside the mouse. It needs neither a focused field nor access to its text.
@MainActor
final class DictationCursorWindow {
    private weak var bar: NSWindow?
    private var panel: NSPanel?
    private var tracking: Task<Void, Never>?

    init(bar: NSWindow) {
        self.bar = bar
    }

    func update(_ caption: String?) {
        guard let caption else { return stop() }
        let draft = DictationCursorText(caption: caption)
        let host: NSHostingView<DictationCursorText>
        if let existing = panel?.contentView as? NSHostingView<DictationCursorText> {
            host = existing
            host.rootView = draft
        } else {
            host = NSHostingView(rootView: draft)
            let window = DictationBarController.overlay(size: host.fittingSize)
            window.setAccessibilityElement(false)
            window.contentView = host
            panel = window
        }
        position(size: host.fittingSize)
        guard tracking == nil else { return }
        panel?.orderFrontRegardless()
        // Only track while there is a live draft. A stationary mouse needs no layout or redraw.
        tracking = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled, let panel = self?.panel else { return }
                self?.position(size: panel.frame.size)
            }
        }
    }

    func stop() {
        tracking?.cancel()
        tracking = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func position(size: CGSize) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        else { return }
        let frame = Self.frame(for: size, by: mouse, in: screen.visibleFrame, avoiding: bar?.frame ?? .null)
        if panel?.frame != frame { panel?.setFrame(frame, display: true) }
    }

    /// Use AppKit coordinates throughout, including displays to the left of or below the main one.
    /// The panel includes transparent padding for the shadow, so only the text box needs to fit.
    static func frame(for size: CGSize, by mouse: CGPoint, in area: CGRect, avoiding bar: CGRect) -> CGRect {
        let margin = DictationCursorText.margin
        let width = size.width - 2 * margin
        let height = size.height - 2 * margin
        let bounds = area.insetBy(dx: 6, dy: 6)
        let right = mouse.x + 18
        let left = mouse.x - 10 - width
        let preferred = right + width <= bounds.maxX ? right : left
        let x = min(bounds.maxX - width, max(bounds.minX, preferred))
        let below = CGRect(x: x, y: min(bounds.maxY, mouse.y - 8) - height, width: width, height: height)
        var y = below.minY
        if y < bounds.minY || below.intersects(bar) {
            y = max(bounds.minY, mouse.y + 10)
            let above = CGRect(x: x, y: y, width: width, height: height)
            if above.intersects(bar) { y = bar.maxY + 4 }
        }
        return CGRect(x: x - margin, y: min(y, bounds.maxY - height) - margin, width: size.width, height: size.height)
    }
}

struct DictationCursorText: View {
    static let margin: CGFloat = 14
    let caption: String

    var body: some View {
        let words = caption.suffix(512).split(whereSeparator: \.isNewline).joined(separator: " ")
        Text(verbatim: words)
            .font(.system(size: 14))
            .foregroundStyle(Color(nsColor: .textColor))
            .underline(true, color: Color(nsColor: .systemBlue))
            .lineLimit(1).truncationMode(.head)
            .padding(.horizontal, 9).frame(height: 30)
            .frame(maxWidth: 420)
            .background {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color(nsColor: .textBackgroundColor))
                    .shadow(color: .black.opacity(0.22), radius: 6, y: 2)
            }
            .padding(Self.margin)
            .fixedSize()
            .accessibilityHidden(true)
    }
}
