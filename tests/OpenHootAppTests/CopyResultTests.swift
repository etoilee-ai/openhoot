import AppKit
import Foundation
import Testing

@testable import OpenHootContracts
@testable import OpenHootDesktop
@testable import OpenHootPresentation

/// Every "Copy result" entry puts `resultText` on the pasteboard through `TextPasteboard`. These tests
/// paste it back from a private pasteboard, so they never read or replace what the user copied.
@MainActor
struct CopyResultTests {
    private func pasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("ai.adastralab.openhoot.tests.copy.\(UUID().uuidString)"))
    }

    private func task(
        status: TaskSnapshot.Status = .done, summary: String?, detail: String?
    ) -> TaskSnapshot {
        TaskSnapshot(
            id: "copy", seq: 1, origin: .user, kind: .metric, title: "Query",
            dispatchText: "Querying",
            status: status, progress: nil, summary: summary, detail: detail, startedAt: 1,
            finishedAt: 2)
    }

    private func paste(_ snapshot: TaskSnapshot) -> String? {
        let board = pasteboard()
        defer { board.releaseGlobally() }
        guard let text = snapshot.resultText, TextPasteboard.copy(text, to: board) else {
            return nil
        }
        return board.string(forType: .string)
    }

    private struct Case: Decodable {
        let name: String
        let taskStatus: String
        let summary: String
        let detail: String
        let copy: String
    }

    /// The core's split of real executor answers, pinned by OpenHootCoreTests on the same file.
    @Test func pastedTextIsTheReturnedAnswerForEveryCoreSplit() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("task-result-cases.json")
        let cases = try JSONDecoder().decode([Case].self, from: Data(contentsOf: file))
        #expect(!cases.isEmpty)
        for item in cases {
            let status = try #require(TaskSnapshot.Status(rawValue: item.taskStatus))
            let snapshot = task(status: status, summary: item.summary, detail: item.detail)
            #expect(paste(snapshot) == item.copy, "\(item.name)")
        }
    }

    @Test func aSummaryAloneIsTheWholeResult() {
        #expect(paste(task(summary: "One-line answer", detail: nil)) == "One-line answer")
        #expect(paste(task(summary: "One-line answer", detail: " \n")) == "One-line answer")
        #expect(task(summary: " ", detail: "\n").resultText == nil)
    }

    @Test func copyReplacesEverythingThatWasOnThePasteboard() throws {
        let board = pasteboard()
        defer { board.releaseGlobally() }
        board.clearContents()
        let rich = Data("old".utf8)
        board.setData(rich, forType: .rtf)
        board.setString("old", forType: .string)

        #expect(TextPasteboard.copy("新的结果", to: board))
        #expect(board.string(forType: .string) == "新的结果")
        #expect(board.data(forType: .rtf) == nil)
    }

    /// Dictation said at a password field: still pasted by hand, but clipboard managers are told
    /// it is concealed and transient, so they keep it out of their history.
    @Test func concealedCopyCarriesTheMarkersClipboardManagersSkip() throws {
        let board = pasteboard()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(Data("old".utf8), forType: .rtf)

        #expect(TextPasteboard.copy("hunter2", to: board, concealed: true))
        #expect(board.string(forType: .string) == "hunter2")
        #expect(board.data(forType: .rtf) == nil)
        let types = board.types ?? []
        #expect(types.contains(TextPasteboard.concealedType))
        #expect(types.contains(TextPasteboard.transientType))
        #expect(TextPasteboard.copy("plain", to: board))
        #expect(!(board.types ?? []).contains(TextPasteboard.concealedType))
    }

    @Test func aResultPageImageReplacesThePasteboardAsPNGAndTIFF() throws {
        let board = pasteboard()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("old", forType: .string)
        let image = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: 4, pixelsHigh: 6, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: 0, bitsPerPixel: 0))

        #expect(ImagePasteboard.copy(image, to: board))
        #expect(board.string(forType: .string) == nil)
        let png = try #require(board.data(forType: .png).flatMap(NSBitmapImageRep.init(data:)))
        #expect(png.pixelsWide == 4 && png.pixelsHigh == 6)
        let tiff = try #require(board.data(forType: .tiff).flatMap(NSBitmapImageRep.init(data:)))
        #expect(tiff.pixelsWide == 4 && tiff.pixelsHigh == 6)
    }

    @Test func openHootInputCountsOnlyDeliveredTextAndPreservesPrivacyOnCopyFailure() {
        let board = pasteboard()
        defer { board.releaseGlobally() }
        for concealed in [false, true] {
            let copied = TextInsertion.copy("words", to: board, concealed: concealed)
            #expect(copied.deliveryConfirmed && copied.concealed == concealed)
            let failed = TextInsertion.copy("", to: board, concealed: concealed)
            #expect(!failed.deliveryConfirmed && failed.concealed == concealed)
            #expect(board.string(forType: .string) == "words")
        }
        #expect(TextInsertion.Outcome.inserted(app: "Editor").deliveryConfirmed)
    }

    @Test func emptyTextLeavesThePasteboardAlone() {
        let board = pasteboard()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("kept", forType: .string)

        #expect(!TextPasteboard.copy("", to: board))
        #expect(board.string(forType: .string) == "kept")
    }
}
