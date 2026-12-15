import Foundation
import OpenHootContracts

/// Pinned browser compiler, bundled locally so generated pages never load a CDN.
package enum TailwindRuntime {
    package static let version = "4.3.5"
    /// Installed Apps must never fall back to a build-machine SwiftPM resource path.
    package static func resourceURL(appBundle: Bundle = .main) -> URL? {
        let bundle: Bundle?
        if appBundle.bundleURL.pathExtension == "app" {
            bundle = appBundle.resourceURL.flatMap {
                Bundle(url: $0.appendingPathComponent("OpenHootPageRendering.bundle"))
            }
        } else {
            bundle = Bundle.module
        }
        return bundle?.url(forResource: "tailwind-browser", withExtension: "js")
    }

    private static let source: String? = resourceURL().flatMap {
        try? String(contentsOf: $0, encoding: .utf8)
    }

    package static func validate() throws {
        guard let source, !source.isEmpty else {
            throw GenerativeUIError.message("GenerativeUI 页面资源缺失，请重新安装 App。")
        }
    }

    package static let inlineScript: String = {
        guard let source else { return "" }
        let escaped = source.replacingOccurrences(
            of: "</script", with: "<\\/script", options: .caseInsensitive)
        return "<script data-gui-runtime=\"tailwind\">\(escaped)</script>"
    }()
}
