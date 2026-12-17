import AppKit
import SwiftUI
import Testing

@testable import OpenHootDesktop
@testable import OpenHootInterface
@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct SkydiveStatusOverlayTests {
    private func overlay(notched: Bool = false) -> ActivityOverlayModel {
        ActivityOverlayModel(
            geometry: NotchGeometry(
                hasNotch: notched, notchWidth: 184, rowHeight: 32, topInset: notched ? 0 : 6,
                centerX: 680, topY: 900, screenWidth: 1360))
    }

    @Test func captionTracksSpeechAndResultsWithoutExposingToolDetails() throws {
        let state = overlay().skydive
        func line() -> SkydiveStatusLine? { SkydiveStatusLine.current(state) }
        #expect(line() == nil)
        state.phase = .preparing
        #expect(line()?.text == state.phase.title)
        state.phase = .listening
        #expect(line()?.text == state.phase.title)
        state.showResult("Earlier response")
        state.chat.transcribing(String(repeating: "语音", count: 120) + "\n新的指令")
        let live = try #require(line())
        #expect(live.speaking && live.caption.count <= 160 && live.caption.hasSuffix(" 新的指令"))
        #expect(!live.caption.contains("\n"))
        state.phase = .understanding
        state.chat.recognized("Open Calendar")
        #expect(line()?.text == "Open Calendar")
        state.phase = .acting
        let call = state.chat.begin("desktop_find")
        #expect(line()?.text == "Open Calendar")
        state.chat.end(call, status: "Returned")
        state.phase = .codex
        state.chat.responding("Intermediate response")
        #expect(line()?.text == state.phase.title)
        state.chat.reply("Ask again")
        state.phase = .listening
        state.question = "Which one?"
        #expect(line()?.text == "Which one?")
        state.showResult("Failed", failed: true)
        #expect(line()?.text == "Failed" && line()?.failed == true)
        state.detail = nil
        #expect(line()?.text == "Which one?" && !state.resultFailed)
        state.phase = .off
        #expect(line() == nil && state.chat.entries.isEmpty)
    }

    @Test func longLiveCaptionsFollowTheNewestTextAndFinalResultsKeepTheBeginning() throws {
        let state = overlay().skydive
        state.phase = .understanding
        state.showInference("GPT-6.1 Terra")
        let body = String(repeating: "More words ", count: 20)
        state.thinking(body + "\nlatest thought")
        let summary = try #require(SkydiveStatusLine.current(state))
        #expect(summary.followsLatest && summary.thinking && !summary.speaking)
        #expect(summary.caption.count <= 160 && summary.caption.hasSuffix(" latest thought"))
        state.responding("Answer " + body + "\nlatest reply")
        let reply = try #require(SkydiveStatusLine.current(state))
        #expect(reply.followsLatest && !reply.speaking && !reply.thinking)
        #expect(reply.caption.count <= 160 && reply.caption.hasSuffix(" latest reply"))
        state.phase = .listening
        state.showResult("Answer " + body + "\nlatest reply")
        let result = try #require(SkydiveStatusLine.current(state))
        #expect(!result.followsLatest && !result.speaking && result.caption.hasPrefix("Answer "))
        #expect(!result.caption.contains("latest reply"))
    }

    @Test func islandShowsActionsThenFinalResultWithoutAddingChatRows() {
        let state = overlay().skydive
        state.phase = .acting
        state.chat.recognized("Select a control")
        for kind: SkydivePointerEvent.Kind in [.move, .click, .typing, .scroll, .key] {
            state.showPointerAction(kind)
            let action = state.actionLabel
            #expect(action != nil && SkydiveStatusLine.current(state)?.text == action)
            state.showPointerAction(.working)
            #expect(state.actionLabel == action)
        }
        state.phase = .listening
        state.showPointerAction(.key)
        #expect(state.actionLabel == nil)
        state.showResult("Opened Calendar")
        #expect(SkydiveStatusLine.current(state)?.text == "Opened Calendar")
        state.detail = nil
        #expect(SkydiveStatusLine.current(state)?.text == state.phase.title)
        #expect(state.chat.entries.count == 1)
        state.phase = .off
        #expect(SkydiveStatusLine.current(state) == nil)
    }

    @Test func otherCardsKeepTheOriginalPanelAndPointerBehavior() {
        for notched in [false, true] {
            let model = overlay(notched: notched)
            model.skydive.phase = .listening
            let top = CGPoint(x: 680, y: 881)
            #expect(model.showsSkydiveStatus && !model.contains(top))
            #expect(!model.contains(CGPoint(x: 680, y: 832)))
            model.show(hint: AppText(verbatim: "Another activity"))
            #expect(!model.showsSkydiveStatus && model.contains(top))
            model.show(hint: nil)
            model.connectorReviewHeight = NotchGeometry.confirmation
            #expect(!model.showsSkydiveStatus && model.contains(top))
            model.connectorReviewHeight = nil
            #expect(model.showsSkydiveStatus)
            model.skydive.phase = .off
            #expect(!model.showsSkydiveStatus && model.showsIsland == notched)
        }
    }

    @Test(arguments: [true, false]) func captionStaysInsideTheIslandAndDisappearsOnStop(notched: Bool) async throws {
        let model = overlay(notched: notched)
        let view = ActivityOverlayView(model: model, meter: LevelMeter())
            .environment(\.forceReduceMotion, true).environment(\.accessibilityEnabled, true)
        let host = NSHostingView(rootView: view)
        host.sizingOptions = []
        let window = NSWindow(
            contentRect: CGRect(origin: .zero, size: model.geometry.canvasSize),
            styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        defer { window.contentView = nil }
        func caption() -> AnyObject? { accessibilityNode("skydive.overlay.caption", in: host) }
        func task() -> AnyObject? { accessibilityNode("skydive.overlay.task", in: host) }
        model.skydive.phase = .listening
        model.skydive.microphoneActive = true
        let idle = model.layout
        model.skydive.chat.transcribing(String(repeating: "先读取这条指令", count: 20))
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { caption() != nil }
        let label = try #require(caption()?.accessibilityFrame?())
        let frame = host.accessibilityFrame()
        let top = frame.maxY - model.geometry.topInset
        #expect(abs(label.midX - frame.midX) < 18)
        #expect(label.width <= model.layout.width && label.height <= NotchGeometry.glanceLine)
        #expect(label.maxY <= top - (notched ? model.rowHeight : 0) + 1)
        #expect(label.minY >= top - model.layout.height - 1)
        model.skydive.chat.transcribing("打开日历")
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            caption()?.accessibilityLabel?() == "打开日历"
        }
        let short = try #require(caption()?.accessibilityFrame?())
        #expect(short.width < label.width && abs(short.midX - label.midX) < 2)
        #expect(task() == nil && model.layout == idle)
        model.skydive.chat.recognized("打开日历")
        model.skydive.resetStatus()
        model.skydive.phase = .understanding
        model.skydive.associateSpeech("打开日历")
        model.skydive.phase = .acting
        model.skydive.showPointerAction(.typing)
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            caption()?.accessibilityLabel?() == model.skydive.actionLabel && task()?.accessibilityLabel?() == "打开日历"
        }
        let running = model.layout
        #expect(running.width == model.geometry.hoverWidth && running.height > idle.height)
        #expect(!model.contains(CGPoint(x: 680, y: 900 - running.height + 4)))
        let draft = String(repeating: "补充", count: 60) + "新的要求"
        model.skydive.transcribing(draft)
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            task()?.accessibilityLabel?() == draft
        }
        let longTitle = try #require(task()?.accessibilityFrame?())
        #expect(longTitle.width < running.width && longTitle.height <= NotchGeometry.glanceLine)
        #expect(model.layout == running && caption()?.accessibilityLabel?() == model.skydive.actionLabel)
        model.skydive.transcribing("")
        model.skydive.phase = .listening
        model.skydive.showResult("Opened Calendar")
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            caption()?.accessibilityLabel?() == "Opened Calendar" && task()?.accessibilityLabel?() == "打开日历"
        }
        let title = try #require(task()?.accessibilityFrame?())
        let result = try #require(caption()?.accessibilityFrame?())
        #expect(model.layout == running && title.minY > result.maxY)
        #expect(title.maxY <= top - (notched ? model.rowHeight : 0) + 1)
        #expect(result.minY >= top - running.height - 1)
        #expect(abs(title.midX - result.midX) < 2)
        let bitmap = try renderPreview(notched ? "skydive-status" : "skydive-status-pill", in: host)
        // Accessibility can see clipped labels, so check for rendered text on both lines.
        let scale = CGFloat(bitmap.pixelsHigh) / host.bounds.height
        for rect in [title, result] {
            let middle = frame.maxY - rect.midY
            let center = Int((rect.midX - frame.minX) * scale)
            let rows = Int((middle - 7) * scale)..<Int((middle + 7) * scale)
            let ink = ((center - 48)..<(center + 48)).filter { x in
                rows.contains { y in
                    guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                    return color.alphaComponent > 0.8
                        && min(color.redComponent, color.greenComponent, color.blueComponent) > 0.4
                }
            }
            #expect(ink.count > 16)
        }
        model.skydive.detail = nil
        try await waitForLayout(in: host, timeout: .milliseconds(200)) {
            task() == nil && caption()?.accessibilityLabel?() == model.skydive.phase.title
        }
        #expect(model.layout == idle)
        model.skydive.phase = .off
        try await waitForLayout(in: host, timeout: .milliseconds(200)) { caption() == nil }
        #expect(caption() == nil && task() == nil && !window.isVisible)
    }
}
