import AppKit
import Observation
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The window for what shows while speaking: at the bottom centre of the screen with the keyboard,
/// above the Dock. It never takes focus, so the field being typed into keeps it, and it lets clicks
/// through except on the shape while that has buttons. The window keeps its size; the shape in it
/// changes, so nothing around the shape moves.
@MainActor
package final class DictationBarController {
    package struct Actions {
        package var cancel, done, undo, useAsSpoken: @MainActor () -> Void
        /// True once the words are on the clipboard.
        package var copyAsSpoken: @MainActor () -> Bool

        package init(
            cancel: @escaping @MainActor () -> Void = {}, done: @escaping @MainActor () -> Void = {},
            undo: @escaping @MainActor () -> Void = {}, useAsSpoken: @escaping @MainActor () -> Void = {},
            copyAsSpoken: @escaping @MainActor () -> Bool = { false }
        ) {
            self.cancel = cancel
            self.done = done
            self.undo = undo
            self.useAsSpoken = useAsSpoken
            self.copyAsSpoken = copyAsSpoken
        }
    }

    static let canvas = CGSize(width: 640, height: 420)
    /// Below the shape, for its shadow.
    static let floor: CGFloat = 40
    /// Between the shape and the Dock or the bottom of the screen.
    private static let margin: CGFloat = 16

    private let model: DictationModel
    private let stage = DictationBarStage()
    private let panel: NSPanel
    private let cursor: DictationCursorWindow
    private var placed: String?
    private var closing: Task<Void, Never>?
    private var pointerTimer: Timer?
    private var pointerMonitors: [Any] = []

    package init(
        model: DictationModel, meter: LevelMeter, actions: Actions = .init(), forceReduceMotion: Bool = false
    ) {
        self.model = model
        panel = Self.overlay(size: Self.canvas)
        cursor = DictationCursorWindow(model: model, stage: stage, bar: panel, forceReduceMotion: forceReduceMotion)
        stage.open = false
        let host = FirstClickHostingView(
            rootView: DictationBarView(model: model, meter: meter, stage: stage, actions: actions)
                .environment(\.forceReduceMotion, forceReduceMotion))
        host.sizingOptions = []
        panel.contentView = host
        follow()
    }

    /// A transparent window over every app and Space. It has no `.stationary`: with it the window
    /// can be missing from another app's full-screen Space.
    static func overlay(size: CGSize) -> NSPanel {
        let panel = DictationReviewPanel(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The shapes draw their own; the window would keep the shadow of the first one.
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.animationBehavior = .none
        // OpenHoot is hardly ever the app in front while someone dictates.
        panel.allowsToolTipsWhenApplicationIsInactive = true
        panel.ignoresMouseEvents = true
        return panel
    }

    private func follow() {
        withObservationTracking {
            _ = (model.phase, model.startedAt)
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.follow()
            }
        }
    }

    private func update() {
        cursor.update()
        guard model.visible else { return leave() }
        closing?.cancel()
        closing = nil
        // The person may have gone to another display since the last recording.
        if !stage.open || placed != model.id { place() }
        guard !stage.open else { return }
        panel.orderFrontRegardless()
        stage.open = true
        watchPointer()
        stayOnScreen()
    }

    private func place() {
        placed = model.id
        // The main screen is the one with the keyboard, not the first one.
        guard let area = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        panel.setFrame(Self.frame(in: area), display: true)
    }

    static func frame(in area: CGRect) -> CGRect {
        CGRect(
            x: (area.midX - canvas.width / 2).rounded(), y: area.minY + margin - floor, width: canvas.width,
            height: canvas.height)
    }

    /// Ordering a window front while a full-screen Space comes in can leave it behind.
    private func stayOnScreen() {
        Task { [weak self] in
            for _ in 0..<3 {
                try? await Task.sleep(for: .milliseconds(200))
                guard let self, self.stage.open, !self.panel.occlusionState.contains(.visible) else { return }
                self.panel.orderFrontRegardless()
            }
        }
    }

    /// The shape fades first.
    private func leave() {
        guard stage.open else { return }
        stage.open = false
        stopPointer()
        closing = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            self?.panel.orderOut(nil)
        }
    }

    // MARK: Pointer

    /// As the island does it: the timer notices the shape changing under a resting pointer, the
    /// monitors answer a moving one at once.
    private func watchPointer() {
        guard pointerTimer == nil else { return }
        let timer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackPointer() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pointerTimer = timer
        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged]
        let global = NSEvent.addGlobalMonitorForEvents(matching: moves) { [weak self] _ in
            MainActor.assumeIsolated { self?.trackPointer() }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: moves) { [weak self] event in
            MainActor.assumeIsolated { self?.trackPointer() }
            return event
        }
        pointerMonitors = [global, local].compactMap { $0 }
    }

    private func stopPointer() {
        pointerTimer?.invalidate()
        pointerTimer = nil
        for monitor in pointerMonitors { NSEvent.removeMonitor(monitor) }
        pointerMonitors = []
        panel.ignoresMouseEvents = true
        stage.over = false
    }

    private func trackPointer() {
        let shape = Self.onScreen(stage.frame, in: panel.frame)
        let over = DictationBarLook.takesClicks(model) && shape.contains(NSEvent.mouseLocation)
        if panel.ignoresMouseEvents == over { panel.ignoresMouseEvents = !over }
        if stage.over != over { stage.over = over }
        model.pointer(inside: over)
    }

    /// From the hosting view's coordinates, which start at the top, to the screen's.
    static func onScreen(_ frame: CGRect, in window: CGRect) -> CGRect {
        CGRect(
            x: window.minX + frame.minX, y: window.maxY - frame.maxY, width: frame.width, height: frame.height)
    }
}

/// The first click acts, although OpenHoot is not the app in front.
final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// What the window knows and the model does not.
@MainActor
@Observable
final class DictationBarStage {
    /// The window is on screen, so the shape can come in.
    var open = true
    /// The pointer is on the shape while it has something to click.
    var over = false
    /// The dictation whose words cannot stay by the cursor. They show at the bottom instead.
    var lostCaret: String?
    /// The shape in the window, for the pointer.
    @ObservationIgnored var frame = CGRect.zero
    @ObservationIgnored let bars = DictationBarMeter()
    @ObservationIgnored private let choice: @MainActor () -> AppPreferences.SpeakingDisplay

    init(choice: @escaping @MainActor () -> AppPreferences.SpeakingDisplay = { AppPreferences.speakingDisplay() }) {
        self.choice = choice
    }

    /// Where the words of this recording show. Only dictation types at the cursor.
    func display(of model: DictationModel) -> AppPreferences.SpeakingDisplay {
        let choice = choice()
        guard choice == .cursor else { return choice }
        return model.kind == .input && lostCaret != model.id ? .cursor : .bottom
    }
}

/// What the shape shows at one moment.
struct DictationBarLook: Equatable {
    enum Action: Equatable {
        case undo
        case view

        var title: String {
            switch self {
            case .undo: L10n.text("撤销", "Undo")
            case .view: L10n.text("查看", "View")
            }
        }
    }

    enum Press: Equatable {
        case cancel
        case done
        case action(Action)
    }

    var bars: DictationBarMeter.Motion?
    var words: String?
    var clock: String?
    var buttons = false
    var action: Action?
    var ticked = false
    /// The last lines of the words so far, when they show at the bottom.
    var panel: [DictationLines.Line]?
    var card = false

    @MainActor
    init?(_ model: DictationModel, at now: Date, display: AppPreferences.SpeakingDisplay, over: Bool) {
        switch model.phase {
        case .hidden: return nil
        case .listening:
            let silent = model.silent(at: now)
            bars = silent ? .still : .voice
            guard !model.practice else { return }
            words = silent ? L10n.text("没有听到声音", "No sound detected") : nil
            let length = model.speakingTime(at: now)
            clock = length >= DictationModel.clockDelay ? Self.clock(length) : nil
            buttons = over
            panel = display == .bottom ? DictationPanel.lines(firm: model.firm, loose: model.loose) : nil
        case .finishing:
            bars = .sweep
            guard model.waiting(at: now) else { return }
            words =
                model.kind == .task
                ? L10n.text("正在处理…", "Working on it…") : L10n.text("正在识别…", "Transcribing…")
        case .verifyingReview:
            // The words are in the field already.
            bars = .sweep
            words = model.waiting(at: now) ? L10n.text("校对中…", "Checking…") : nil
        case .reviewing:
            bars = .sweep
            words = model.caption?.text
        case .pasted: ticked = true
        case .canceled:
            words = model.caption?.text
            action = model.kind == .input ? .undo : nil
        case .changed:
            card = model.changesOpen && model.changes != nil
            words = card ? nil : model.changes?.title
            action = card ? nil : .view
        case .copied, .pasteUnconfirmed, .failed, .deliveryFailed, .unheard, .reviewFailed, .polishFailed:
            words = model.caption?.text
        }
    }

    /// What moves the shape: a line that comes or goes, but not a word or a second.
    var layout: Self {
        var layout = self
        layout.clock = clock == nil ? nil : ""
        layout.panel = panel?.map { .init(id: $0.id, firm: "", loose: "") }
        return layout
    }

    /// Silence, a long wait and the length of a recording show without an event.
    @MainActor static func watchesTime(_ model: DictationModel) -> Bool {
        switch model.phase {
        case .listening, .finishing, .verifyingReview: true
        default: false
        }
    }

    @MainActor static func takesClicks(_ model: DictationModel) -> Bool {
        switch model.phase {
        case .listening: !model.practice
        case .canceled: model.kind == .input
        case .changed: true
        default: false
        }
    }

    static func clock(_ length: TimeInterval) -> String {
        let (minutes, seconds) = Int(length).quotientAndRemainder(dividingBy: 60)
        guard minutes >= 60 else { return String(format: "%d:%02d", minutes, seconds) }
        return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, seconds)
    }
}

/// The shape at the bottom of its window.
struct DictationBarView: View {
    let model: DictationModel
    let meter: LevelMeter
    var stage = DictationBarStage()
    var actions = DictationBarController.Actions()
    @ReduceMotion private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.5, paused: !DictationBarLook.watchesTime(model))) { context in
            let look =
                stage.open
                ? DictationBarLook(model, at: context.date, display: stage.display(of: model), over: stage.over) : nil
            ZStack(alignment: .bottom) {
                if let look {
                    DictationBarShape(look: look, model: model, meter: meter, stage: stage, actions: actions)
                        .transition(reduceMotion ? .opacity.animation(.linear(duration: 0.12)) : .dictationShape)
                }
            }
            .animation(.linear(duration: 0.14), value: look == nil)
        }
        .padding(.bottom, DictationBarController.floor)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .environment(\.colorScheme, .dark)
    }
}

private struct DictationBarShape: View {
    let look: DictationBarLook
    let model: DictationModel
    let meter: LevelMeter
    let stage: DictationBarStage
    let actions: DictationBarController.Actions
    @ReduceMotion private var reduceMotion
    /// The recordings that ended while this shape was up.
    @State private var endings = 0

    var body: some View {
        let outline = RoundedRectangle(cornerRadius: look.panel != nil || look.card ? 4 : 3, style: .continuous)
        content
            .clipShape(outline)
            .background { outline.fill(DictationBarColor.body).shadow(color: .black.opacity(0.22), radius: 6, y: 4) }
            .overlay { outline.strokeBorder(DictationBarColor.edge).allowsHitTesting(false) }
            .background {
                // Without a trait the value is not passed on.
                Color.clear.accessibilityElement().accessibilityLabel(model.spoken ?? "").accessibilityValue(heard)
                    .accessibilityAddTraits(.isStaticText).accessibilityIdentifier("dictation-bar")
            }
            .accessibilityElement(children: .contain)
            .onGeometryChange(for: CGRect.self) {
                $0.frame(in: .global)
            } action: {
                stage.frame = $0
            }
            // Inside the animation, so that the middle and the lower edge stay where they are.
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.84), value: look.layout)
            .keyframeAnimator(initialValue: 1.0, trigger: endings) { shape, scale in
                shape.scaleEffect(reduceMotion ? 1 : scale, anchor: .bottom)
            } keyframes: { _ in
                // The press is felt in the shape before anything else changes.
                MoveKeyframe(0.955)
                SpringKeyframe(1, duration: 0.4, spring: Spring(response: 0.26, dampingRatio: 0.62))
            }
            .onChange(of: model.phase) { before, now in
                if before == .listening, now == .finishing { endings += 1 }
            }
    }

    @ViewBuilder private var content: some View {
        ZStack(alignment: .bottom) {
            if let lines = look.panel {
                DictationPanel(
                    look: look, lines: lines, bars: stage.bars, meter: meter, assistant: model.kind == .task,
                    press: press
                )
                .id(model.startedAt).transition(.dictationPart)
            } else if look.card, let changes = model.changes {
                DictationChangesCard(
                    changes: changes, spoken: model.spokenWords, restorable: model.restorable, actions: actions,
                    close: model.hide
                )
                .transition(.dictationPart)
            } else {
                DictationPill(
                    look: look, bars: stage.bars, meter: meter, assistant: model.kind == .task, press: press
                )
                .transition(.dictationPart)
            }
        }
    }

    /// VoiceOver reads what the shape shows in words beside its state.
    private var heard: String {
        if look.panel != nil, let words = model.liveCaption { return words }
        return look.bars == nil ? "" : look.words ?? ""
    }

    private func press(_ press: DictationBarLook.Press) {
        switch press {
        case .cancel: actions.cancel()
        case .done: actions.done()
        case .action(.undo): actions.undo()
        case .action(.view): model.openChanges()
        }
    }
}

extension AnyTransition {
    fileprivate static var dictationShape: AnyTransition {
        .asymmetric(
            insertion: .opacity.animation(.linear(duration: 0.12)).combined(
                with: .scale(scale: 0.90, anchor: .bottom).animation(.spring(response: 0.24, dampingFraction: 0.80))),
            removal: .opacity.animation(.linear(duration: 0.14)).combined(
                with: .scale(scale: 0.96, anchor: .bottom).animation(.spring(response: 0.24, dampingFraction: 0.80))))
    }
}
