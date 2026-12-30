import Foundation
import OpenHootDomain
import OpenHootPorts
import OpenHootSupport

/// What a capture is for (`capture.start` `kind`).
enum CaptureKind: Equatable {
    /// One request to OpenHoot (docs/design/core/behavior.md, 语音任务).
    case openHootTask
    /// Text for the App to type: transcription only.
    case dictation
}

/// One capture's provider stream, transcript and detection. A stopped run keeps them all
/// while it finishes in the background, so the next capture starts at once with a run of its own.
@MainActor
final class CaptureRun {
    enum Phase: String { case starting, on, stopping, off }
    enum WordRisk { case none, localOnly, astra }

    let owner: UUID
    let captureID = UUID().uuidString.lowercased()
    /// The complete recording can extend beyond the endpoint that closes a spoken task.
    var transcript = TranscriptAssembler()
    var transcriptEnded = false
    /// Password-field dictation is never saved or polished.
    var sensitive = false
    var rawOnly = false
    var earlyReview = false
    var allowsContextVocabulary: Bool { astraReview || earlyReview }
    var allowsLocalSavedVocabulary = false
    /// Once supplied to the decoder, private spellings may appear in either transcript.
    var usedDictationVocabulary = false
    let startedAt = nowMS()
    /// A finishing run keeps its detector: one detector serves one request at a time, and a newer
    /// capture's requests must not cancel this run's final detection.
    let detector: any TaskDetecting
    /// This capture's runtime-log counters and heartbeat, kept while it finishes.
    let telemetry: CaptureTelemetry
    private(set) var detection: DetectionWorkflow!
    var stream: (any TranscriptionStream)?
    var phase = Phase.starting
    let kind: CaptureKind
    var audioChannels = 1
    /// The App's id for its dictation or spoken task, echoed on its transcription updates.
    var clientCaptureID: String?
    var polish: PolishDictation?
    var polishing: Task<(text: String, failed: Bool, elapsed: Duration?), Never>?
    /// Local confidence cannot opt a sensitive capture into the Astra transcript path.
    var wordRisk: WordRisk = .none
    var astraReview: Bool { wordRisk == .astra }
    /// The App cancelled this dictation: its audio is transcribed no further and nothing is
    /// polished.
    var discarded = false
    /// Closed sentences already sent to the App as final transcripts.
    var sentSentences = 0
    var openHootTask: Bool { kind == .openHootTask }
    var timer: Task<Void, Never>?
    var lastDiagnosticAt = 0.0

    var capturing: Bool { phase == .starting || phase == .on }

    init(
        owner: UUID, kind: CaptureKind, detector: any TaskDetecting, telemetry: CaptureTelemetry,
        detection makeDetection: (CaptureRun) -> DetectionWorkflow
    ) {
        self.owner = owner
        self.kind = kind
        self.detector = detector
        self.telemetry = telemetry
        detection = makeDetection(self)
    }
}
