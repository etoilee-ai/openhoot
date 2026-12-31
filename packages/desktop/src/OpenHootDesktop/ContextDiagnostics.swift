import Foundation
import Synchronization

/// Times relative to the desktop stop event. Negative values indicate overlap with recording.
/// A turn starts here when its frame has been written to the local app-server pipe.
final class ContextTiming: Sendable {
    private let stamps = Mutex([String: Int64]())

    func mark(_ event: String) {
        let time = Int64(DispatchTime.now().uptimeNanoseconds)
        stamps.withLock {
            if $0[event] == nil { $0[event] = time }
        }
    }

    func reviewer(_ name: String, _ event: String) {
        switch event {
        case "prepare", "launch", "thread", "turn", "firstDelta", "completed": mark(name + "." + event)
        default: break
        }
    }

    func offsets() -> [String: Int64]? {
        stamps.withLock { times in
            guard let stop = times["stop"] else { return nil }
            return times.mapValues { ($0 - stop) / 1_000_000 }
        }
    }
}

/// One ordinary dictation with local diagnostics enabled. Only names grounded in visible text belong here.
/// A draft, an edit, a saved-only spelling or an error message must never become a field.
@MainActor
package final class ContextTrace {
    struct Entry: Encodable, Sendable {
        let id = UUID()
        let started = Date()
        var source: String?
        var scanEnd: String?
        var windowAttempts: Int?
        var windowFailure: String?
        var recognizedLines: Int?
        var lunaProposed: Int?
        var lunaEditCount: Int?
        var astraProposed: Int?
        var astraEditCount: Int?
        var lineCount = 0
        var readMS: UInt64?
        var phase = "reading"
        var extraction = "notStarted"
        var extractionMS: UInt64?
        var extracted = [String]()
        var firstPassHints = [String]()
        var verifiedLines = 0
        var lunaBodyLines = 0
        var lunaHints = [String]()
        var lunaTotal: Int?
        var lunaSelected = [String]()
        var lunaPrivateNames: [String]?
        var lunaDecision: String?
        var lunaMS: UInt64?
        var astraHints = [String]()
        var astraTotal: Int?
        var matchedDictionaryCount: Int?
        var matchedScreenTerms: [String]?
        var astraMS: UInt64?
        var firstPassCharacters: Int?
        var draftCharacters: Int?
        var editorCharacters: Int?
        var polishMS: Int?
        var polishFailed: Bool?
        var insertedFallback: Bool?
        var parallel: Bool?
        var proposed: Int?
        var valid: Int?
        var inFirstPass: [String]?
        var inDraft: [String]?
        var inEditor: [String]?
        var status: String?
        var sinceStopMS: [String: Int64]?
    }

    let timing = ContextTiming()
    fileprivate weak var journal: ContextDiagnostics?
    var entry = Entry() {
        didSet {
            guard let journal else { return }
            entry.sinceStopMS = timing.offsets()
            journal.replace(entry)
        }
    }

    private func matches(in text: String) -> [String] {
        var seen = Set<String>()
        let folded = text.lowercased()
        return (entry.extracted + entry.lunaSelected).filter {
            seen.insert($0).inserted
                && AstraDictationReview.matchesWholeSpan(
                    $0.lowercased(), in: folded, requireUnique: false)
        }
    }

    func compare(raw: String, draft: String) {
        let rawTerms = matches(in: raw)
        let draftTerms = matches(in: draft)
        update {
            $0.firstPassCharacters = raw.count
            $0.draftCharacters = draft.count
            $0.inFirstPass = rawTerms
            $0.inDraft = draftTerms
        }
    }

    func update(_ change: (inout Entry) -> Void) {
        change(&entry)
    }

    package func draftReady(_ draft: String, polishMS: Int?, polishFailed: Bool) {
        timing.mark("draft")
        update {
            $0.draftCharacters = draft.count
            $0.polishMS = polishMS
            $0.polishFailed = polishFailed
        }
    }

    package func firstPass(_ terms: [String]) {
        entry.firstPassHints = terms
    }

    package func editorText(_ text: String) {
        entry.editorCharacters = text.count
        entry.inEditor = matches(in: text)
    }

    package func status(_ code: String) {
        timing.mark(code)
        entry.status = code
    }
}

/// Separate from the system log, History and telemetry. Never open the file to read past sessions.
/// The next ordinary delivery starts a fresh rolling log after a relaunch.
@MainActor
package final class ContextDiagnostics {
    private let file: URL
    private let queue: DispatchQueue
    private var recent = [ContextTrace.Entry]()

    package init(home: URL, queue: DispatchQueue = DispatchQueue(label: "OpenHoot.context-terms", qos: .utility)) {
        file = home.appendingPathComponent("openhoot-input/context-terms.json")
        self.queue = queue
    }

    /// Do not publish anything during capture. A private, concealed or cancelled delivery has no row.
    package func delivered(_ trace: ContextTrace) {
        guard trace.journal == nil else { return }
        trace.timing.mark("delivery")
        trace.entry.sinceStopMS = trace.timing.offsets()
        trace.journal = self
        recent.insert(trace.entry, at: 0)
        if recent.count > 20 { recent.removeLast() }
        persist()
    }

    fileprivate func replace(_ entry: ContextTrace.Entry) {
        guard let index = recent.firstIndex(where: { $0.id == entry.id }) else { return }
        recent[index] = entry
        persist()
    }

    private func persist() {
        queue.async { [recent, file] in
            do {
                let encoder = JSONEncoder()
                encoder.dateEncodingStrategy = .iso8601
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(recent)
                let files = FileManager.default
                let folder = file.deletingLastPathComponent()
                try files.createDirectory(
                    at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let staged = folder.appendingPathComponent(".context-terms-\(UUID().uuidString)")
                defer { try? files.removeItem(at: staged) }
                guard files.createFile(atPath: staged.path, contents: data, attributes: [.posixPermissions: 0o600]),
                    rename(staged.path, file.path) == 0
                else { throw CocoaError(.fileWriteUnknown) }
            } catch {
                InputDiagnostics.record("context", "diagnosticsSaveFailed")
            }
        }
    }
}
