import AppKit
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI
import Testing

@testable import OpenHootViews

@Suite @MainActor
struct DictationBarLayoutTests {
    private let canvas = CGSize(width: 332, height: 64)

    private func render(
        _ words: String, enabled: Bool, legacyEnabled: Bool = false, preview: String? = nil,
        result: DictationModel.Phase? = nil, voice: Bool = false
    ) throws -> NSBitmapImageRep {
        let suite = "DictationBarLayoutTests." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        if legacyEnabled { defaults.set(true, forKey: "openhoot.capsuleLiveText") }
        if enabled { defaults.set(true, forKey: AppPreferences.capsuleLiveTextKey) }
        let model = DictationModel()
        let session = VoiceSessionModel()
        if voice {
            session.beginCapture(in: model)
            let id = try #require(session.id)
            #expect(session.accept(.init(id: id, captureID: session.captureID)))
            model.heardTaskDraft(.init(text: words, id: model.id))
        } else {
            model.begin()
            model.heard(DictationTranscript(text: words, id: model.id))
        }
        if let result { model.show(result) }
        let view = DictationBarView(model: model, meter: LevelMeter())
            .defaultAppStorage(defaults)
            .environment(\.forceReduceMotion, true)
            .frame(width: canvas.width, height: canvas.height)
            .background(Color.white)
        let host = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: canvas),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        return try withExtendedLifetime(window) {
            host.layoutSubtreeIfNeeded()
            if let preview { return try renderPreview(preview, in: host) }
            let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            return bitmap
        }
    }

    private func isDark(_ bitmap: NSBitmapImageRep, x: Int, y: Int) -> Bool {
        guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
        return color.redComponent < 0.45
    }

    /// Black capsule on white: measure its outer edges independently of the glyphs in the middle.
    private func bounds(_ bitmap: NSBitmapImageRep) throws -> CGRect {
        let xs = (0..<bitmap.pixelsWide).filter { isDark(bitmap, x: $0, y: bitmap.pixelsHigh / 2) }
        let ys = (0..<bitmap.pixelsHigh).filter { isDark(bitmap, x: bitmap.pixelsWide / 2, y: $0) }
        let x = try #require(xs.first)
        let lastX = try #require(xs.last)
        let y = try #require(ys.first)
        let lastY = try #require(ys.last)
        let scale = CGFloat(bitmap.pixelsWide) / canvas.width
        return CGRect(
            x: CGFloat(x) / scale, y: CGFloat(y) / scale,
            width: CGFloat(lastX - x + 1) / scale, height: CGFloat(lastY - y + 1) / scale)
    }

    @Test func voiceTaskNeverDrawsTheBottomBarEvenWithLiveCaptionsEnabled() throws {
        for captions in [false, true] {
            let image = try render("A spoken task", enabled: captions, voice: true)
            let drawsBar = (0..<image.pixelsWide).contains { isDark(image, x: $0, y: image.pixelsHigh / 2) }
            #expect(!drawsBar)
        }
        let capture = DictationModel()
        capture.begin()
        #expect(capture.showsBar)
        capture.begin(.task)
        #expect(capture.visible && !capture.showsBar)
        capture.handling()
        #expect(!capture.showsBar)
        capture.begin(.input)
        #expect(capture.showsBar)
        capture.finishing()
        #expect(capture.showsBar)
        capture.hide()
        #expect(!capture.showsBar)
    }

    @Test func anUnconfirmedPasteShowsTheWarningEvenWithLiveTextOff() throws {
        let warning = try bounds(render("", enabled: false, result: .pasteUnconfirmed))
        let withDraft = try bounds(
            render(String(repeating: "words ", count: 32), enabled: true, result: .pasteUnconfirmed))
        #expect(warning == withDraft)
        #expect(warning.width > DictationBarController.size.width)
        #expect(warning.width < DictationBarController.maximumWidth)
    }

    @Test func previousLiveTextSettingDoesNotOptInToPasswordFieldDrafts() throws {
        let words = "A draft"
        let compact = try bounds(render(words, enabled: false))
        let upgraded = try bounds(render(words, enabled: false, legacyEnabled: true))
        let optedIn = try bounds(render(words, enabled: true, legacyEnabled: true))
        #expect(upgraded == compact)
        #expect(optedIn.width > compact.width)
    }

    @Test func expandsFromTheCompactWaveformToOneCentredLine() throws {
        let short = "周末去河边散步"
        let long = String(repeating: short + "。", count: 9)
        let compact = try bounds(render(long, enabled: false))
        let empty = try bounds(render("", enabled: true))
        let growing = try bounds(render(short, enabled: true))
        let full = try bounds(render(long, enabled: true))
        #expect(abs(compact.width - 92) <= 2)
        #expect(empty == compact)
        #expect(compact.width < growing.width && growing.width < full.width)
        #expect(abs(full.width - 300) <= 2)
        for frame in [compact, growing, full] {
            #expect(abs(frame.height - 36) <= 2)
            #expect(abs(frame.midX - canvas.width / 2) <= 1)
        }
    }

    @Test func overflowShowsTheRevisedTail() throws {
        let prefix = String(repeating: "今天天气很好。", count: 6)
        let old = try render(prefix + "我们去河边散步", enabled: true, preview: "capsule-live-transcript")
        // Leave more than a viewport between the prefix and the last word so its predicted
        // position can be checked without comparing font rasterization across machines.
        let edited = try render(prefix + String(repeating: "\u{2003}", count: 32) + "新书", enabled: true)
        func brightestInk(_ bitmap: NSBitmapImageRep, in columns: Range<Int>) -> CGFloat {
            let scale = CGFloat(bitmap.pixelsWide) / canvas.width
            var brightest: CGFloat = 0
            for x in Int(CGFloat(columns.lowerBound) * scale)..<Int(CGFloat(columns.upperBound) * scale) {
                for y in Int(23 * scale)..<Int(41 * scale) {
                    let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                    brightest = max(brightest, color?.redComponent ?? 0)
                }
            }
            return brightest
        }
        let faded = brightestInk(old, in: 82..<94)
        #expect(faded > 0.16 && faded < 0.65)
        #expect(brightestInk(old, in: 130..<170) > 0.8)
        #expect(brightestInk(edited, in: 130..<240) < 0.3)
        #expect(brightestInk(edited, in: 282..<302) > 0.8)
    }
}
