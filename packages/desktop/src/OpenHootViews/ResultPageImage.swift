import AppKit
import WebKit

/// The shown result page as one image, top to bottom, exactly as it looks on screen. WebKit
/// snapshots only what is on screen, and its PDF output draws transparent gradients wrongly, so the
/// page is scrolled one screen at a time under a still cover and the screens are joined into one
/// image. Elements fixed to the viewport appear once per screen.
@MainActor
package enum ResultPageImage {
    /// Large enough for a long report, small enough for messaging apps to accept.
    private static let maximumPixels: CGFloat = 16_000

    package enum Failure: Error { case emptyPage }

    /// The whole page at `scale` pixels per point, smaller only past `maximumPixels`.
    package static func render(_ webView: WKWebView, scale: CGFloat) async throws
        -> NSBitmapImageRep
    {
        let viewport = webView.bounds.size
        let metrics =
            try await webView.callAsyncJavaScript(
                "return [scrollY, document.documentElement.scrollHeight]", contentWorld: .page)
            as? [Double] ?? []
        guard metrics.count == 2, viewport.width > 0, viewport.height > 0 else {
            throw Failure.emptyPage
        }
        let restoreY = metrics[0]
        let height = min(CGFloat(metrics[1]), maximumPixels)
        let pixelScale = min(scale, maximumPixels / max(viewport.width, height))
        guard height > 0,
            let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: Int(viewport.width * pixelScale),
                pixelsHigh: Int(height * pixelScale), bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                bitsPerPixel: 0)
        else { throw Failure.emptyPage }
        bitmap.size = CGSize(width: viewport.width, height: height)

        // The person keeps seeing the page as it was while it scrolls underneath.
        let cover = NSImageView(frame: webView.bounds)
        cover.image = try? await webView.takeSnapshot(configuration: nil)
        cover.imageScaling = .scaleAxesIndependently
        webView.addSubview(cover)
        defer { cover.removeFromSuperview() }

        let configuration = WKSnapshotConfiguration()
        configuration.afterScreenUpdates = true
        var screens: [(top: CGFloat, image: NSImage)] = []
        // The person's scroll position comes back even when a screen could not be taken.
        func restoreScroll() async {
            _ = try? await webView.callAsyncJavaScript(
                "window.scrollTo(0, y)", arguments: ["y": restoreY], contentWorld: .page)
        }
        do {
            var top: CGFloat = 0
            while top < height {
                let shown =
                    try await webView.callAsyncJavaScript(
                        """
                        window.scrollTo(0, top);
                        // Two frames let the scrolled screen paint; the timer covers a page WebKit
                        // is not drawing frames for, which would never call back.
                        await new Promise(done => {
                          requestAnimationFrame(() => requestAnimationFrame(done));
                          setTimeout(done, 150);
                        });
                        return scrollY;
                        """, arguments: ["top": Double(top)], contentWorld: .page) as? Double ?? 0
                let image = try await webView.takeSnapshot(configuration: configuration)
                screens.append((CGFloat(shown), image))
                top += viewport.height
            }
        } catch {
            await restoreScroll()
            throw error
        }
        await restoreScroll()

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        ResultPanelAppearance.backgroundColor.setFill()
        CGRect(origin: .zero, size: bitmap.size).fill()
        for screen in screens {
            // AppKit draws from the bottom; the page's top is the image's top.
            screen.image.draw(
                in: CGRect(
                    x: 0, y: height - screen.top - viewport.height, width: viewport.width,
                    height: viewport.height))
        }
        NSGraphicsContext.restoreGraphicsState()
        return bitmap
    }
}
