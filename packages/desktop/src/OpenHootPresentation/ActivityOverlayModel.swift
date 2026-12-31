import AppKit
import Observation
import OpenHootContracts
import OpenHootInterface

@MainActor
@Observable
package final class ActivityOverlayModel {
    package static let toastDuration = 2.0
    /// The longest other news waits behind a received request; its dispatch or the end of the
    /// spoken task normally settles it long before.
    package static let receivingLimit = 30.0
    /// A finished task's summary is the result the speaker waited for, so it stays up longer.
    package static let doneToastDuration = 4.0

    /// An answer stays up long enough to read: four seconds, a tenth of a second more for every
    /// character beyond twenty, at most eight.
    package static func answerToastDuration(_ text: String) -> Double {
        min(8, doneToastDuration + Double(max(0, text.count - 20)) * 0.1)
    }
    /// A toast that others are waiting behind gives way sooner, so cues never trail the conversation by long.
    package static let crowdedToastDuration = 1.3
    package static let actionNoticeDuration = 6.0
    package static let gatherWindow = 0.06
    /// Open, the island covers the menu-bar items next to the notch, so it lets go of them almost at once.
    package static let hoverLeaveGrace = 0.05
    /// How long the pointer rests on the task line before the sheet unfolds, so a pointer passing over
    /// it on the way elsewhere does not open it.
    package static let hoverOpenDelay = 0.15
    /// How long the detail sheet's buttons ignore clicks after the sheet switched task by itself.
    package static let detailSettle = 0.8
    /// How long a launch says it is ready before the island closes into the notch.
    package static let launchReadyDuration = 2.5

    /// The panel may be hidden or occluded while a question remains expanded.
    package var islandVisible = false {
        didSet { publishQuestionCard() }
    }
    package var connectorReviewHeight: CGFloat? {
        didSet {
            // A confirmation takes the microphone. A task must not resume in the background.
            if confirmingConnectorAction, voiceQuestion != nil { voiceQuestion = nil }
            publishQuestionCard()
        }
    }
    package var confirmingConnectorAction: Bool { connectorReviewHeight != nil }
    /// A Computer Use confirmation the person folded away by hand; pointing at the island unfolds
    /// it.
    package var connectorReviewFolded = false
    @ObservationIgnored package var onUnfoldConnectorReview: (() -> Void)?
    /// How tall the detail sheet's content is, as the sheet measures it: a running task or a short
    /// result keeps the island short.
    package internal(set) var sheetHeight = NotchGeometry.sheet
    /// The `sheetContent` that `sheetHeight` was measured for.
    var sheetMeasuredFor: String?
    package var geometry: NotchGeometry

    /// A launch from a saved session shows on the island instead of opening the main window.
    package enum Launch: Equatable { case connecting, ready }
    package internal(set) var launch: Launch?
    /// A click on the island while it shows the launch opens the main window.
    @ObservationIgnored package var onOpenMainWindow: (() -> Void)?
    @ObservationIgnored var launchTimer: Task<Void, Never>?

    package internal(set) var core = CoreState.initial
    package internal(set) var transcript: Transcript?
    package internal(set) var tasks: [TaskSnapshot] = [] {
        didSet {
            clearSettledQuestions()
            publishQuestionCard()
        }
    }
    package internal(set) var archivedTasks: [TaskSnapshot] = []
    @ObservationIgnored var openHootTaskActivity = OpenHootTaskActivity()
    package var resultPhases: [String: ResultPage.Status] = [:] {
        didSet { refreshGlance() }
    }
    /// The line under the closed island, paced so a chatty executor does not flicker it.
    package internal(set) var glance: Glance?
    /// How long a task's progress line stays before a newer one replaces it.
    package var glanceHold = 4.0
    @ObservationIgnored var glanceSince: ContinuousClock.Instant?
    @ObservationIgnored var glanceTimer: Task<Void, Never>?
    /// A spoken task read the front window and its capsule is up: two eyes beside the notch for as
    /// long as the capsule is, with no words under them.
    var watchingScreen = false
    /// What Computer Use is doing on this Mac, as the App reports it.
    var computerUse: Presence?
    /// Computer Use at work tells more than the eyes about the screen read when the request began.
    package var presence: Presence? { computerUse ?? (watchingScreen ? .screen : nil) }
    /// The line under the notch for `presence`: only Computer Use at work has one.
    package var presenceLine: String? { computerUse?.line() }
    package internal(set) var capturing = false
    /// Home and its action must agree even when another connection owns the audio.
    package enum CaptureControl { case start, stopLocal, stopAttached, stopping }
    var captureStopPending = false

    /// The App's own recording is dictation, whose text must arrive before anything else starts.
    package var dictating = false
    /// The recording has ended and the helper is still working out what was said. The microphone
    /// is free, so the next recording can start before this result arrives, except after dictation.
    package var understandingCapture: Bool { connected && !capturing && core.capture == .stopping }

    package var captureControl: CaptureControl {
        if understandingCapture, dictating { return .stopping }
        if capturing { return .stopLocal }
        guard core.isCapturing else { return .start }
        return captureStopPending ? .stopping : .stopAttached
    }

    package func requestedCaptureStop() {
        captureStopPending = core.isCapturing
    }

    package internal(set) var connected = false
    /// Retained for state comparisons only. Clients must read currentExecutors.
    var executors: ExecutorsSnapshot?
    /// Identifies the current connection only after it supplies its own executor snapshot.
    package internal(set) var executorSessionID: UUID?
    /// When each executor entered its current state, so an install's elapsed time does not restart
    /// when the page showing it is rebuilt.
    package internal(set) var executorStateSince: [ExecutorsSnapshot.ID: Date] = [:]
    /// Problems on the app's side (microphone, core process); the core reports its own in `core.error`.
    /// A connection failure temporarily takes precedence over the last capture problem.
    @ObservationIgnored package var connectionProblem: AppText? {
        didSet { refreshProblem() }
    }
    @ObservationIgnored var captureProblem: (message: AppText, action: IslandAction?)?
    var localProblemText: AppText?
    package var localProblem: String? { localProblemText?.text }
    package internal(set) var problemAction: IslandAction?
    /// Home already offers the model and permission actions in its setup checklist.
    package var homeProblemAction: IslandAction? {
        problemAction?.homeSetupID == nil ? problemAction : nil
    }
    /// Shown for as long as it is set: what the user has to do before capture can start.
    var hintText: AppText?
    package var hint: String? { hintText?.text }
    /// The capture shortcut's name, set by the app; nil while the saved shortcut cannot be used.
    package var captureShortcut: AppText?

    package internal(set) var pointerInside = false
    package internal(set) var detailOpen = false {
        didSet { publishQuestionCard() }
    }
    package internal(set) var detailTaskID: String? {
        didSet { publishQuestionCard() }
    }
    /// The user picked a tab other than the newest: the open sheet stays on it while tasks arrive.
    @ObservationIgnored var detailPinned = false
    /// False for a moment after the sheet changed task by itself, so a click aimed at the task that was
    /// on show never acts on the one that replaced it.
    package internal(set) var detailActionsReady = true
    package internal(set) var toast: Toast?
    /// What a click on the information toast on show does.
    var toastAction: IslandAction?
    package var menuOpen = false

    /// A row's button: the action of a problem or of an information toast.
    package struct IslandAction {
        let title: AppText
        let homeSetupID: UUID?
        package var label: String { title.text }
        package var run: @MainActor () -> Void

        package init(label: AppText, homeSetupID: UUID? = nil, run: @escaping @MainActor () -> Void) {
            title = label
            self.homeSetupID = homeSetupID
            self.run = run
        }
    }

    @ObservationIgnored package var onCue: ((Cue) -> Void)?
    /// The wake acknowledgement's own sound, apart from the task cues.
    @ObservationIgnored package var onWake: (() -> Void)?
    /// The person stopped speaking a spoken task: the end sound dictation also ends with (owner
    /// 2026-12-04), whether they ended it, the core heard the request end, or the core stopped
    /// listening; with or without a request.
    @ObservationIgnored package var onRequestEnd: (() -> Void)?
    @ObservationIgnored package var onCancel: ((String) -> Void)?
    @ObservationIgnored package var onShowResult: ((TaskSnapshot) -> Void)?
    /// "Useful" / "Not useful" for a completed task revision; the App sends it to the core.
    @ObservationIgnored package var onFeedback: ((TaskSnapshot, TaskFeedbackChoice) -> Void)?
    /// A person explicitly opened a task detail. Its fields and status stay with the view.
    @ObservationIgnored package var onTaskDetailOpened: ((String) -> Void)?
    /// `task.reply`: an answer to an asking task, or "Run now" for a waiting one; the App sends it.
    @ObservationIgnored package var onReply: ((AppMessage) -> Void)?
    /// Sends `task.openSession`.
    @ObservationIgnored package var onOpenSession: ((AppMessage) -> Void)?

    package typealias Question = TaskQuestionReference

    /// The question the island opened by itself when it was asked: it stays open
    /// until the task is answered, here or elsewhere, or the person collapses it.
    package internal(set) var questionOnShow: Question? {
        didSet { publishQuestionCard() }
    }
    /// The question in sight on the island: the one it opened by itself, or one the person opened.
    /// OpenHoot listens for a spoken answer to it; a question folded away is not listened to.
    package var questionCard: Question? {
        guard islandVisible, showsDetail, !confirmingConnectorAction, let id = detailTaskID,
            answeredQuestion?.question.taskID != id
        else { return nil }
        guard let task = islandTasks.first(where: { $0.id == id }), Self.canReply(task) else { return nil }
        return task.questionReference
    }
    /// The question whose microphone the person pressed in the main window.
    package internal(set) var voiceQuestion: Question? {
        didSet { publishQuestionCard() }
    }
    /// The one question OpenHoot listens for: the one asked for in the main window, else the one in
    /// sight on the island.
    package var listeningQuestion: Question? {
        guard !confirmingConnectorAction else { return nil }
        if let voiceQuestion, let task = asking(voiceQuestion), Self.canReply(task) { return voiceQuestion }
        guard let questionCard, replyDrafts[questionCard] == nil else { return nil }
        return questionCard
    }
    /// A question answered on the island: its card stays a moment, saying how, before the island
    /// closes.
    package struct AnsweredQuestion: Equatable {
        package let question: Question
        package let title: String
        package let text: String
        /// The answers as the buttons read.
        package let options: [String]
        package let choice: Int?
        /// The words OpenHoot heard, when the answer was spoken.
        package let heard: String?
    }
    package internal(set) var answeredQuestion: AnsweredQuestion? {
        didSet { publishQuestionCard() }
    }
    /// The answer sent to the question in sight, until the core moves the task on.
    @ObservationIgnored var replied: AnsweredQuestion?
    /// The App starts and stops listening for a spoken answer as the card comes and goes.
    @ObservationIgnored package var onQuestionCard: ((Question?) -> Void)?
    @ObservationIgnored var publishedQuestionCard: Question?
    /// Whether OpenHoot hears a spoken answer to the question on show; the App sets it.
    package var questionListening = ReplyListening.off
    /// "Listen again" on the question after the listening window ran out.
    @ObservationIgnored package var onListenAgain: (() -> Void)?
    /// The person closed the microphone of the question on show.
    @ObservationIgnored package var onStopListening: (() -> Void)?
    /// Questions the person collapsed: they no longer open by themselves.
    @ObservationIgnored var foldedQuestions: Set<Question> = []
    /// Questions already answered aloud, until the core's update arrives: a second sentence meanwhile
    /// is not another answer.
    @ObservationIgnored var answeredAloud: Set<Question> = []
    /// Answers being typed, kept while their question is still open.
    var replyDrafts: [Question: String] = [:]
    @ObservationIgnored var questionCloseTimer: Task<Void, Never>?
    /// How long an answered question's card stays, showing the answer, before the island closes.
    package static let answeredQuestionDuration = 2.5

    struct CueTask {
        let id: String
        let snapshot: TaskSnapshot?
        /// Shown once already and put back behind a new request, or the dispatch of a request that
        /// already sounded when it was received: it shows without its sound.
        var quiet = false
    }
    enum Pending {
        case cue(Cue, task: CueTask)
        case notice(AppText)
        case homeSetup
        case info(AppText, action: IslandAction?)
    }
    @ObservationIgnored var heardWakes: [String] = []
    /// Something was said since the latest wake: a spoken task that ends now has a request.
    @ObservationIgnored var requestWords = false
    /// The wake whose request the island said it received.
    @ObservationIgnored var receivedWake: String?
    /// The wake whose end has sounded: once per stop, again if they go on after an endpoint.
    @ObservationIgnored var endSoundedWake: String?
    /// A spoken task's request is said and nothing has come of it yet. The island shows nothing for
    /// it: the capsule at the bottom of the screen turns until the island shows the agent task it
    /// became, the text is typed, or the capsule says nothing came of it. Other
    /// news waits meanwhile, so the request's dispatch takes its turn first.
    package internal(set) var receivingRequest = false
    @ObservationIgnored var receivingTimer: Task<Void, Never>?
    /// Tasks dispatched for the latest wake (a spoken task or a call by name): their cues go first, and
    /// while the person is speaking only they, problems and notices reach the island.
    @ObservationIgnored var requested: Set<String> = []
    /// Whether the island was listening at the last state change, to resume the queue when it stops.
    @ObservationIgnored var wasListening = false
    /// The result the island opened by itself; it closes with its turn unless the pointer is on it.
    @ObservationIgnored var resultOnShow: String?
    @ObservationIgnored var queue: [Pending] = []
    /// The cue toast on show, and until when a cue of the same kind still joins it.
    @ObservationIgnored var told: (cue: Cue, tasks: [CueTask], joinUntil: ContinuousClock.Instant)?
    @ObservationIgnored var toastTimer: Task<Void, Never>?
    @ObservationIgnored var leaveTimer: Task<Void, Never>?
    @ObservationIgnored var hoverOpenTimer: Task<Void, Never>?
    @ObservationIgnored var lineHover = TaskLineHover()
    @ObservationIgnored var detailSettleTimer: Task<Void, Never>?

    package init(geometry: NotchGeometry) {
        self.geometry = geometry
    }
    /// The time `ringTasks` is judged at; it moves when an ended task's retention runs out.
    var ringClock = Date()
    @ObservationIgnored var ringTimer: Task<Void, Never>?
}

package enum Tone: Equatable { case running, done, failed, muted }

/// One line under the notch row.
package enum RowContent: Equatable {
    case finished(tone: Tone, chip: String, text: String)
    case running(title: String, startedAt: Double)
    case transcript(text: String, speaker: String?, final: Bool)
    case quiet(String)
    case hint(String)
    case notice(String, action: String?)
    case problem(String, action: String?)
    /// Launch from a saved session, in place of the main window: connecting, then ready.
    case launch(String, ready: Bool)

    /// Rows with the same identity update in place; a different one slides in.
    package var identity: String {
        switch self {
        case .finished(_, let chip, let text): "finished:\(chip):\(text)"
        case .running(let title, _): "running:\(title)"
        case .transcript: "transcript"
        case .quiet(let text): "quiet:\(text)"
        case .hint(let text): "hint:\(text)"
        case .notice(let text, _): "notice:\(text)"
        case .problem(let text, _): "problem:\(text)"
        case .launch(let text, let ready): "launch:\(ready):\(text)"
        }
    }
}

/// What the closed island says under the notch about the task in progress, so the spinning ring is
/// never all there is to see.
package struct Glance: Equatable {
    package enum Stage: Equatable {
        /// The executor is working; `text` is its latest progress line, or the title before one arrives.
        case executing
        /// The executor finished and the core is choosing how to show the result.
        case preparing
        /// The saved result page is loading.
        case loading
    }

    package var taskID: String
    package var stage: Stage
    package var text: String

    /// Copy is chosen when shown, so a language switch never leaves the old language on the island.
    @MainActor package func line(in language: AppLanguage = AppPreferences.language()) -> String {
        switch stage {
        case .executing: text
        case .preparing:
            L10n.text("正在整理结果：\(text)", "Preparing result: \(text)", language: language)
        case .loading:
            L10n.text(
                "正在加载已保存的页面：\(text)", "Loading saved page: \(text)", language: language)
        }
    }
}

/// Listening and delivery states for the visible question or confirmation.
package enum ReplyListening: Equatable {
    case off, preparing, listening, transcribing
    case hearing(String, tentative: String)
    case judging(heard: String)
    case heard(String)
    case ended
    case paused
}

/// What the island tells beside the notch of OpenHoot looking at or using this Mac:
/// the screen a spoken task just read, shown by the eyes alone, or what Computer
/// Use looks at, works in or waits for, also in words.
package enum Presence: Equatable {
    case screen
    case looking(app: String)
    case acting(app: String)
    /// About to act in front, waiting for the person to stop using the keyboard and mouse.
    case waiting

    /// The words under the notch; none for the screen a spoken task read as it began.
    @MainActor package func line(in language: AppLanguage = AppPreferences.language()) -> String? {
        switch self {
        case .screen: nil
        case .looking(let app):
            L10n.text("正在看「\(app)」", "Looking at \(app)", language: language)
        case .acting(let app):
            L10n.text("正在操作「\(app)」", "Working in \(app)", language: language)
        case .waiting:
            L10n.text(
                "你在用电脑，停手后继续", "Waiting until you stop using the computer",
                language: language)
        }
    }
}

package enum Toast: Equatable {
    case cue(Cue, tasks: [TaskSnapshot])
    /// A problem the user has to know about.
    case notice(AppText, action: AppText?)
    case homeSetup(AppText, action: AppText?)
    /// Plain information about something the user just did, such as turning result pages off.
    case info(AppText, action: AppText?)

    /// Nil when none of the cue's tasks is known to the app: the cue still sounds and takes its turn.
    @MainActor var row: RowContent? { row(in: AppPreferences.language()) }

    @MainActor func row(in language: AppLanguage) -> RowContent? {
        switch self {
        case .cue(let cue, let tasks): ActivityOverlayModel.toastRow(cue, tasks, language: language)
        case .notice(let text, let action), .homeSetup(let text, let action):
            .problem(text.text(in: language), action: action?.text(in: language))
        case .info(let text, let action):
            .notice(text.text(in: language), action: action?.text(in: language))
        }
    }
}
