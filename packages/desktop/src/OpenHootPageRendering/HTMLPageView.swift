import OpenHootContracts
import SwiftUI
import WebKit

/// Embed one client's canvas in a SwiftUI view. A canvas can be mounted in one view at a time.
/// Removing this view does not cancel generation or suppress the client's HTML completion callback.
public struct HTMLPageView: NSViewRepresentable {
    public let renderer: HTMLPageRenderer

    public init(renderer: HTMLPageRenderer) { self.renderer = renderer }

    public func makeNSView(context: Context) -> WKWebView { renderer.webView }
    public func updateNSView(_ view: WKWebView, context: Context) {}
}
