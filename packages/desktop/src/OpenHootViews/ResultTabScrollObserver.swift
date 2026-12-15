import AppKit
import SwiftUI

/// SwiftUI's macOS scroll content keeps its own coordinate origin. Read the native clip view so
/// the animation toolbar also follows trackpad scrolling, without selecting a different tab.
struct ResultTabScrollObserver: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollObserverView {
        let view = ScrollObserverView()
        view.onScroll = onScroll
        return view
    }

    func updateNSView(_ view: ScrollObserverView, context: Context) {
        view.onScroll = onScroll
    }

    final class ScrollObserverView: NSView {
        var onScroll: ((CGFloat) -> Void)?
        private weak var clipView: NSClipView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observeClipView()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            observeClipView()
        }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private func observeClipView() {
            let next = window == nil ? nil : enclosingScrollView?.contentView
            guard next !== clipView else { return }
            NotificationCenter.default.removeObserver(
                self, name: NSView.boundsDidChangeNotification, object: clipView)
            clipView = next
            guard let next else { return }
            next.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(
                self, selector: #selector(scrolled),
                name: NSView.boundsDidChangeNotification, object: next)
            scrolled()
        }

        @objc private func scrolled() {
            if let clipView { onScroll?(clipView.bounds.minX) }
        }

        deinit { NotificationCenter.default.removeObserver(self) }
    }
}
