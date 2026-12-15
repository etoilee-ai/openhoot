import Foundation
import OpenHootContracts

/// The model owns markup, design and local interactions; the host owns data access and playback.
public struct HTMLDocument: Codable, Equatable, Sendable {
    public var title: String
    public var html: String
    public var css: String?
    public var javascript: String?

    public init(title: String, html: String, css: String? = nil, javascript: String? = nil) {
        self.title = title
        self.html = html
        self.css = css
        self.javascript = javascript
    }
    public func validate() throws {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, title.count <= 200,
            !html.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else {
            throw GenerativeUIError.message("页面需要 title 和非空 html")
        }
        guard html.utf8.count <= 500_000, (css?.utf8.count ?? 0) <= 80_000,
            (javascript?.utf8.count ?? 0) <= 80_000
        else {
            throw GenerativeUIError.message("页面过大，请精简 HTML、CSS 或 JavaScript")
        }
    }
    /// First in head: generated markup cannot relax the policy.
    public static let contentPolicy =
        "default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'; frame-src 'none'; object-src 'none'; base-uri 'none'; form-action 'none'; worker-src 'none'; media-src 'none'"
    public var renderedHTML: String {
        let style = (css ?? "").replacingOccurrences(
            of: "</style", with: "<\\/style", options: .caseInsensitive)
        let script = (javascript ?? "").replacingOccurrences(
            of: "</script", with: "<\\/script", options: .caseInsensitive)
        return Self.streamPrefix(title: title) + "<style>\(style)</style>" + html
            + "<script>\(script)</script>" + Self.streamSuffix
    }
    public static let streamSuffix = "</body></html>"
    public static func streamPrefix(title: String) -> String {
        """
        <!doctype html><html lang="zh-CN"><head><meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(contentPolicy)">
        <meta name="viewport" content="width=device-width,initial-scale=1">
        <title>\(escape(title))</title>
        <style>
        :where(html){color-scheme:light;color:#17191e}*{box-sizing:border-box}html,body{margin:0;background:transparent}
        html,body,body>main{height:auto!important;min-height:0!important;max-height:none!important}
        html,body{overscroll-behavior:none!important}
        body>main{overflow:visible!important;width:100%!important;max-width:none!important;margin:0!important}
        body>main[data-gui-surface-shell]{padding:0!important;border:0!important;border-radius:0!important;background:transparent!important;box-shadow:none!important}
        body>main>[data-gui-surface-card]{width:100%!important;max-width:none!important;margin:0!important}
        body{font:13px/1.55 -apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif}
        *{scrollbar-width:none!important}*::-webkit-scrollbar{display:none!important;width:0!important;height:0!important}
        body,body *{-webkit-user-select:none!important;user-select:none!important}
        body input,body textarea,body [contenteditable],body [contenteditable] *{-webkit-user-select:text!important;user-select:text!important}
        img,svg{max-width:100%}button,a,input,select,summary{touch-action:manipulation}
        :focus-visible{outline:2px solid currentColor;outline-offset:3px}
        [data-gui-pending]{opacity:0!important;pointer-events:none!important}
        @media(prefers-reduced-motion:reduce){*,*::before,*::after{animation-duration:.001ms!important;transition-duration:.001ms!important;scroll-behavior:auto!important}}
        </style>\(TailwindRuntime.inlineScript)</head><body>
        """
    }
    public static func safeURL(_ value: String) -> URL? {
        guard let url = URL(string: value),
            ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
            url.host != nil, url.user == nil, url.password == nil
        else { return nil }
        return url
    }
    private static func escape(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(
            of: "<", with: "&lt;"
        )
        .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
    }
}
