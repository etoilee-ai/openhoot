import Foundation
import OpenHootConfiguration
import OpenHootContracts
import XCTest

@testable import OpenHootPageRendering

final class DocumentTests: XCTestCase {
    func testArbitraryMarkupAndOptionalScriptRoundTrip() throws {
        let doc = HTMLDocument(
            title: "自由页面",
            html:
                "<main><table><tr><td>任意结构</td></tr></table><svg viewBox='0 0 10 10'></svg></main>",
            css: "main{display:grid}", javascript: "document.body.dataset.ready='yes'")
        try doc.validate()
        XCTAssertEqual(
            try JSONDecoder().decode(HTMLDocument.self, from: JSONEncoder().encode(doc)), doc)
        let minimal = try JSONDecoder().decode(
            HTMLDocument.self, from: Data(#"{"title":"最小页面","html":"<p>你好</p>"}"#.utf8))
        try minimal.validate()
    }
    func testEmptyAndOversizedPagesRejected() throws {
        XCTAssertThrowsError(try HTMLDocument(title: "", html: "<p>x</p>").validate())
        XCTAssertThrowsError(try HTMLDocument(title: "x", html: " \n ").validate())
        XCTAssertThrowsError(
            try HTMLDocument(title: "x", html: String(repeating: "中", count: 170_000)).validate())
        XCTAssertThrowsError(
            try HTMLDocument(
                title: "x", html: "<p>x</p>", javascript: String(repeating: "x", count: 80_001)
            ).validate())
    }
    func testDocumentPolicyPrecedesModelMarkupAndEscapesBoundaries() throws {
        let doc = HTMLDocument(
            title: "</title><script>bad()</script>", html: "<main>内容</main>", css: "/* </STYLE> */",
            javascript: #"const s="</SCRIPT><script>";"#)
        let html = doc.renderedHTML
        XCTAssertLessThan(
            html.range(of: "Content-Security-Policy")!.lowerBound,
            html.range(of: "<main>")!.lowerBound)
        XCTAssertTrue(html.contains("&lt;/title&gt;"))
        XCTAssertFalse(html.contains("</STYLE>"))
        XCTAssertFalse(html.contains("</SCRIPT>"))
        XCTAssertTrue(html.contains("connect-src 'none'"))
        XCTAssertTrue(html.contains("frame-src 'none'"))
    }
    func testLightHostDefaultsPrecedeThePagesOwnTheme() throws {
        let css = "html{color-scheme:dark;background:#121212;color:#eee}"
        let doc = HTMLDocument(title: "Report", html: "<main>Summary</main>", css: css)
        let html = doc.renderedHTML
        let host = try XCTUnwrap(html.range(of: "color-scheme:light"))
        let page = try XCTUnwrap(html.range(of: "<style>\(css)</style>"))
        XCTAssertLessThan(host.upperBound, page.lowerBound)
    }
    func testOnlyHTTPSourceLinks() {
        for value in [
            "javascript:alert(1)", "file:///etc/passwd", "https://user:password@example.com",
            "data:text/html,x",
        ] { XCTAssertNil(HTMLDocument.safeURL(value)) }
        XCTAssertNotNil(HTMLDocument.safeURL("https://open-meteo.com/en/docs"))
    }
    func testDevelopmentBundleIncludesPinnedRuntime() throws {
        try TailwindRuntime.validate()
        XCTAssertTrue(TailwindRuntime.inlineScript.contains("data-gui-runtime"))
        XCTAssertNotNil(TailwindRuntime.resourceURL())
    }

    func testInstalledAppNeverFallsBackToCheckoutResources() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let app = root.appendingPathComponent("Relocated App.app")
        let contents = app.appendingPathComponent("Contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let plist: [String: Any] = [
            "CFBundleIdentifier": "test.generative.resources", "CFBundlePackageType": "APPL",
        ]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            .write(to: contents.appendingPathComponent("Info.plist"))
        let bundle = try XCTUnwrap(Bundle(url: app))
        XCTAssertNil(TailwindRuntime.resourceURL(appBundle: bundle))
        let resources = contents.appendingPathComponent(
            "Resources/OpenHootPageRendering.bundle")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let runtime = resources.appendingPathComponent("tailwind-browser.js")
        try "// fixture resource".write(to: runtime, atomically: true, encoding: .utf8)
        XCTAssertEqual(TailwindRuntime.resourceURL(appBundle: bundle), runtime)
    }
}
