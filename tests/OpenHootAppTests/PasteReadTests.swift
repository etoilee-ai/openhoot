import AppKit
import Foundation
import Testing

@testable import OpenHootDesktop

/// Every test uses an isolated pasteboard. No real keystrokes are sent.
@Suite @MainActor
struct PasteReadTests {
    private static let quick = PasteRead.Timing(
        minimumWait: .milliseconds(60), answeringSpan: .milliseconds(30),
        maximumWait: .milliseconds(400), probe: .milliseconds(10), poll: .milliseconds(5))

    private func withBoard(_ body: (NSPasteboard) async throws -> Void) async rethrows {
        let board = NSPasteboard(name: .init("openhoot.tests.paste-read.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        try await body(board)
    }

    @Test func aReadAfterPostingReleasesTheClipboard() async {
        await withBoard { board in
            let read = PasteRead(text: "你好，世界")
            #expect(read.write(to: board))
            #expect(read.changeCount == board.changeCount)
            let types = board.types ?? []
            #expect(types.contains(TextPasteboard.concealedType))
            #expect(
                types.contains(TextPasteboard.transientType) && types.contains(PasteRead.generatedType))
            #expect(read.beginPosting())
            #expect(board.string(forType: .string) == "你好，世界")
            let verdict = await read.verdict(timing: Self.quick) { true }
            #expect(verdict == .read)
        }
    }

    @Test func anAppThatAnswersButNeverReadsHadNothingToPasteInto() async {
        await withBoard { board in
            let read = PasteRead(text: "没有输入框")
            #expect(read.write(to: board))
            #expect(read.beginPosting())
            let clock = ContinuousClock()
            let start = clock.now
            let verdict = await read.verdict(timing: Self.quick) { true }
            #expect(verdict == .notRead)
            #expect(
                start.duration(to: clock.now) >= Self.quick.minimumWait, "Never before the wait")
        }
    }

    @Test func aFrozenAppIsGivenTheLongestWait() async {
        await withBoard { board in
            let read = PasteRead(text: "卡住了")
            #expect(read.write(to: board))
            #expect(read.beginPosting())
            let verdict = await read.verdict(timing: Self.quick) { false }
            #expect(verdict == .notResponding)
        }
    }

    @Test func aReadBeforeThePastePreventsPosting() async {
        await withBoard { board in
            let read = PasteRead(text: "剪贴板管理器")
            #expect(read.write(to: board))
            #expect(board.string(forType: .string) == "剪贴板管理器")
            #expect(!read.beginPosting())
        }
    }

    @Test func aLateReadStillCountsWhileTheAppIsBusy() async {
        await withBoard { board in
            let read = PasteRead(text: "晚到的读取")
            #expect(read.write(to: board))
            #expect(read.beginPosting())
            // The first probe reports a busy app. The second delivers the read, after the
            // minimum wait, without depending on a competing task to win a scheduling race.
            var probes = 0
            var timing = Self.quick
            timing.probe = .zero
            timing.maximumWait = .seconds(5)
            let verdict = await read.verdict(timing: timing) { @MainActor in
                probes += 1
                if probes == 2 {
                    try? await Task.sleep(for: Self.quick.minimumWait)
                    _ = board.string(forType: .string)
                }
                return false
            }
            #expect(probes >= 2)
            #expect(verdict == .read)
        }
    }
}
