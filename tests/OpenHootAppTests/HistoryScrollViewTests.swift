import AppKit
import SwiftUI
import Testing

@testable import OpenHootPresentation
@testable import OpenHootViews

@MainActor
struct HistoryScrollViewTests {
    @Test func returningHomeKeepsTheColumnWidthAndRevealsAnOffscreenSentence() async throws {
        _ = NSApplication.shared
        let state = MainWindowState()
        state.selection = .tasks
        let cards = (0..<59).map { "card-\($0)" } + ["current-transcript"]
        let source = SentenceRef(meetingID: "capture", n: 1)
        var widths: Set<CGFloat> = []
        var sentenceFrame = CGRect.null

        let history = HistoryScrollView(state: state) {
            if state.selection == .tasks {
                Text("Task")
            } else {
                ForEach(cards, id: \.self) { card in
                    VStack {
                        Text(card).frame(height: 70)
                        if card == "current-transcript" && state.liveTranscriptOpen {
                            Text("Source sentence")
                                .onGeometryChange(for: CGRect.self) {
                                    $0.frame(in: .global)
                                } action: {
                                    sentenceFrame = $0
                                }
                                .id(source)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .onGeometryChange(for: CGFloat.self) {
                        $0.size.width
                    } action: {
                        widths.insert($0)
                    }
                    .id(card)
                }
            }
        }
        let window = NSWindow(
            contentRect: CGRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.borderless],
            backing: .buffered, defer: false)
        let host = NSHostingView(rootView: history)
        host.sizingOptions = []
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        state.reveal(source)

        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(3)
        repeat {
            host.layoutSubtreeIfNeeded()
            window.display()
            if !sentenceFrame.isNull && host.bounds.contains(sentenceFrame) { break }
            try await Task.sleep(for: .milliseconds(20))
        } while clock.now < deadline

        #expect(widths == [800 - 2 * MainTheme.side(in: 800)])
        #expect(!sentenceFrame.isNull && host.bounds.contains(sentenceFrame))
    }
}
