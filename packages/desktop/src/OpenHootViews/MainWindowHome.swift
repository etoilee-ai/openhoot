import AppKit
import OpenHootClient
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

/// Home: the capture stage and what is being said, above the numbers.
extension MainWindowView {
    var latestTranscript: Transcript? {
        model.transcript == details.excludedTranscript ? nil : model.transcript
    }
    /// The current capture's tasks, under the sentences that dispatched or changed them.
    var liveTasks: RecordTasks {
        RecordTasks(meetingID: details.detail?.captureID, tasks: model.allTasks)
    }

    /// The microphone records, or is starting or stopping.
    var recording: Bool { model.captureControl != .start }
    /// Home shows a capture until what was said in it is worked out.
    var captureActive: Bool { recording || model.understandingCapture }
    /// The current capture has transcript text: the stage folds away and the conversation takes over.
    var heard: Bool {
        guard captureActive else { return false }
        if let detail = details.detail, detail.hasTranscript { return true }
        return latestTranscript?.text.isEmpty == false
    }
    var stageAnimation: Animation? { reduceMotion ? nil : .easeOut(duration: 0.4) }
    /// The old words are gone before the sphere crosses them; the new ones wait until it has passed.
    var wordsTransition: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.animation(.easeOut(duration: 0.35).delay(0.3)),
            removal: .opacity.animation(.easeOut(duration: 0.18)))
    }
    /// The stage's row with words: the small sphere's slot and its padding.
    static let listeningRowHeight: CGFloat = 88
    /// Wider than this, lines would be too long to read across.
    static let homeWidth: CGFloat = 1200

    var idleStage: Bool {
        guard let setup = homeSetup else { return false }
        return !HomeOverview.showsCard(setup, state: state)
    }

    /// The page: what starts or shows a capture, then the numbers and the latest dictations.
    var homePage: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let action = model.problemAction {
                Button(action.label, action: action.run).buttonStyle(PageButtonStyle())
                    .padding(.horizontal, MainTheme.pageInset).padding(.vertical, 8)
            }
            // While 「完成设置」 shows, it takes the idle stage's place; put away, the stage
            // comes back (owner 2026-12-07). A capture always shows it.
            if captureActive || idleStage {
                stage.transition(.opacity)
            }
            HistoryScrollView(state: state, maximumWidth: Self.homeWidth) { home }
        }
        .animation(stageAnimation, value: captureActive)
        .animation(stageAnimation, value: idleStage)
        .modifier(PermissionRefresh(permissions: permissions, kinds: PermissionsSection.all))
        .sheet(isPresented: $choosingModels) {
            OnboardingModelPicker(models: speechModels)
        }
    }

    /// The capture stage: a wave of dots while idle, a large sphere while listening. Once words
    /// arrive the sphere shrinks beside the title and the transcript stands under it, newest at
    /// the bottom; opened, the transcript moves to the page below and only the title row stays.
    var stage: some View {
        ZStack(alignment: .topLeading) {
            if heard {
                VStack(spacing: 0) {
                    listening.frame(height: Self.listeningRowHeight, alignment: .top)
                    if !state.liveTranscriptOpen {
                        LiveTranscript(sentences: details.detail?.sentences.count ?? 0) { transcript }
                    }
                }
                .transition(wordsTransition)
            } else {
                stageWords.transition(wordsTransition)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // One button over both forms, so it stays still while the words around it change.
        // Start runs Voice Assistant, so what that waits for takes its place; Stop always stays.
        .overlay(alignment: .topTrailing) {
            Group {
                if recording || assistantAvailable {
                    captureButton
                } else if let needs = homeSetup?.assistantNeeds, let action = needs.action {
                    Button(needs.actionTitle ?? needs.title) { setupAction(action) }.buttonStyle(PageButtonStyle())
                        .accessibilityLabel(
                            "\(ShortcutPurpose.openHootTask.title) · \(needs.actionTitle ?? needs.title)"
                        )
                        .accessibilityIdentifier(action.identifier)
                }
            }
            .padding(16)
        }
        .overlay(alignment: .bottomTrailing) {
            if heard && !state.liveTranscriptOpen {
                copyTranscript.padding(.trailing, 16).padding(.bottom, 14)
            }
        }
        // Between the words and the stage, and aware of where the words are.
        .backgroundPreferenceValue(StageCaption.self) { caption in
            GeometryReader { space in
                CaptureParticles(
                    gathered: captureActive, compact: heard,
                    // The meter also follows the microphone of a spoken reply.
                    meter: model.understandingCapture ? nil : meter,
                    active: state.visible, caption: caption.map { space[$0] })
            }
        }
        .background(alignment: .topLeading) {
            if heard {
                Circle().fill(MainTheme.panel).overlay(Circle().strokeBorder(MainTheme.line))
                    .frame(width: CaptureParticles.slot.width, height: CaptureParticles.slot.height)
                    .offset(x: CaptureParticles.slot.minX, y: CaptureParticles.slot.minY)
                    .transition(wordsTransition).accessibilityHidden(true)
            }
        }
        .background(alignment: .top) { CaptureParticles.stageGlow.opacity(heard ? 0 : 1) }
        .background(MainTheme.stage)
        .frame(height: stageHeight)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MainTheme.line).opacity(heard ? 1 : 0))
        .accessibilityElement(children: .contain).accessibilityLabel(L10n.text("采集", "Capture"))
        .frame(maxWidth: Self.homeWidth)
        .padding(.horizontal, MainTheme.pageInset).padding(.top, 6)
        .frame(maxWidth: .infinity)
        .animation(stageAnimation, value: heard)
        .animation(stageAnimation, value: state.liveTranscriptOpen)
    }

    var stageHeight: CGFloat {
        if heard && state.liveTranscriptOpen { return Self.listeningRowHeight }
        return captureActive ? 216 : 132
    }

    /// The stage's title row once there are words, beside the small sphere.
    var listening: some View {
        HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(listeningLabel).font(.system(size: 17, weight: .semibold))
                    elapsed.font(.system(size: 14)).foregroundStyle(MainTheme.muted)
                }
                .frame(height: 23)
                if let captureSource {
                    Text(captureSource).font(.system(size: 13)).foregroundStyle(MainTheme.muted)
                        .lineLimit(1).frame(height: 18)
                }
            }
            Spacer(minLength: 0)
            // The words say where the transcript goes rather than what the stage does.
            Button(
                state.liveTranscriptOpen
                    ? L10n.text("回到实时", "Back to live")
                    : L10n.text("查看全文", "View full transcript")
            ) { state.liveTranscriptOpen.toggle() }
            .buttonStyle(PlainWordStyle()).frame(height: 34).padding(.trailing, 26)
            captureButton.hidden()
        }
        .padding(.top, 21).padding(.leading, CaptureParticles.slot.maxX + 14).padding(.trailing, 16)
    }

    /// The stage before any words: whether it is ready or listening, and what to do or what records.
    var stageWords: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(captureActive ? listeningLabel : L10n.text("随时可以开始", "Ready when you are"))
                .font(.system(size: 20, weight: .semibold)).tracking(-0.3).frame(height: 26)
            Group {
                if captureActive { captureLine } else { stageHint }
            }
            .font(.system(size: 13)).foregroundStyle(MainTheme.muted).frame(minHeight: 18)
        }
        .anchorPreference(key: StageCaption.self, value: .bounds) { $0 }
        .padding(.horizontal, 22).padding(.bottom, 16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
    }

    /// `0:05 · MacBook Pro Microphone`
    var captureLine: some View {
        HStack(spacing: 0) {
            if elapsedStart != nil {
                elapsed
                Text(verbatim: " · ")
            }
            Text(
                captureSource
                    ?? L10n.text("有人说话后，转写会立刻出现。", "The transcript appears as soon as someone speaks."))
        }
        .lineLimit(1)
    }

    /// What Start does and how to dictate, or what stops either, said only while it is true.
    var stageHint: Text {
        let anywhere = HomeShortcut(hotkey)?.anywhere ?? ""
        let space = L10n.text("", " ")
        guard model.connected else { return Text(L10n.text("连接中…", "Connecting…")) }
        if let needs = homeSetup?.assistantNeeds {
            let status = L10n.text("语音助手：\(needs.status)。", "Voice Assistant: \(needs.status).")
            return Text(status).foregroundStyle(needs.mark == .problem ? MainTheme.danger : MainTheme.muted)
                + Text(space + anywhere)
        }
        guard model.captureShortcut != nil else {
            let problem = Text(model.startHint).foregroundStyle(MainTheme.danger)
            return anywhere.isEmpty ? problem : problem + Text(L10n.text("。", ". ") + anywhere)
        }
        return Text(L10n.text("点「开始」打开语音助手。", "Start opens Voice Assistant.") + space + anywhere)
    }

    var assistantAvailable: Bool { homeSetup?.assistantNeeds == nil }

    var captureButton: some View {
        CaptureButton(
            active: recording,
            unavailable: !model.connected || model.captureControl == .stopping,
            shortcut: model.captureShortcut?.text, action: toggleCapture)
    }

    var elapsedStart: Date? { model.connected ? details.captureStartedAt : nil }

    @ViewBuilder var elapsed: some View {
        if let start = elapsedStart {
            if let end = details.captureEndedAt {
                Text(duration(end.timeIntervalSince(start))).monospacedDigit()
            } else {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text(duration(context.date.timeIntervalSince(start))).monospacedDigit()
                }
            }
        }
    }

    /// The microphone in use, or that nothing is recorded any more.
    var captureSource: String? {
        if model.understandingCapture { return L10n.text("录音已结束", "Recording ended") }
        return try? inputDevices.snapshot.selectedDevice(uid: microphoneUID).name
    }

    var listeningLabel: String {
        if model.understandingCapture {
            return model.dictating
                ? L10n.text("正在整理文字", "Finishing")
                : L10n.text("正在理解你说的话", "Thinking")
        }
        if model.captureControl == .stopping { return L10n.text("正在停止", "Stopping") }
        return model.core.capture == .on ? L10n.text("正在听", "Listening") : L10n.text("正在开始", "Starting")
    }

    /// Below the stage: the transcript when it is opened, otherwise the numbers and the latest
    /// things said (owner 2026-12-02).
    @ViewBuilder var home: some View {
        let opened = heard && state.liveTranscriptOpen
        if opened || (heard && !liveTasks.unplaced.isEmpty) {
            VStack(alignment: .leading, spacing: 12) {
                if opened {
                    transcript
                    HStack {
                        Spacer()
                        copyTranscript
                    }
                }
                linkedTasks
            }
            .padding(.top, 16)
            .id("current-transcript")
            .transition(.opacity)
        }
        if !opened {
            HomeOverview(
                hotkey: hotkey, model: model, records: records, setup: homeSetup, state: state, act: setupAction)
        }
    }

    var homeSetup: HomeSetup? {
        guard permissions.known else { return nil }
        return HomeSetup(
            model: speechModels.setupStatus, taskModelReady: speechModels.captureNotice(forDictation: false) == nil,
            missing: PermissionKind.requiredForDictation.filter { permissions.status($0) != .granted }.map(\.title),
            screenRecordingMissing: permissions.status(.screenRecording) != .granted,
            reopen: permissions.awaitingReopen.contains(.screenRecording),
            snapshot: model.currentExecutors, intent: intentModels.agent)
    }

    func setupAction(_ action: HomeSetup.Action) {
        switch action {
        case .startModel: speechModels.startSetup()
        case .chooseModel: choosingModels = true
        case .allowPermissions:
            guard !permissions.statuses.values.contains(.asking),
                let kind = PermissionsSection.all.first(where: {
                    permissions.status($0) != .granted && !permissions.awaitingReopen.contains($0)
                })
            else { return }
            if permissions.status(kind) == .waiting {
                permissions.openSettings(kind)
                return
            }
            Task { await permissions.request(kind, surface: "home") }
        case .reopen: permissions.reopen()
        case .connect:
            agents.refresh()
            if AgentSetup.needsCheck(model.currentExecutors) { send(.executorsCheck(nil)) }
            connecting = .choosing
        case .signIn(let id): connecting = .signIn(id)
        }
    }

    var copyTranscript: some View {
        CopyTranscriptButton { transcriptText }
            .disabled(details.detail?.hasTranscript != true && latestTranscript == nil)
    }

    @ViewBuilder var linkedTasks: some View {
        let linked = liveTasks.unplaced
        if !linked.isEmpty {
            Hairline()
            Text(
                L10n.text(
                    "未对应到句子的任务 · \(linked.count)",
                    "Tasks without a matching sentence · \(linked.count)")
            )
            .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
            ForEach(linked) { task in
                MainTaskCard(
                    task: task, model: model, state: state, details: details,
                    recordActions: recordActions, placement: "live", sourceLink: true)
            }
        }
    }

    var transcriptText: String {
        if let detail = details.detail, detail.hasTranscript { return detail.text }
        guard let latest = latestTranscript else { return "" }
        return CaptureDetail.Sentence(speaker: latest.speaker, text: latest.text).labeledText
    }

    func duration(_ seconds: TimeInterval) -> String {
        let seconds = max(0, Int(seconds))
        let (hours, minutes) = (seconds / 3600, seconds % 3600 / 60)
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, seconds % 60)
            : String(format: "%d:%02d", minutes, seconds % 60)
    }

    @ViewBuilder var transcript: some View {
        if let detail = details.detail, detail.hasTranscript {
            if details.stale {
                MainNotice(
                    text: L10n.text(
                        "完整转写暂未更新，以下为上次收到的内容。",
                        "The full transcript has not updated. Showing the last received content."),
                    symbol: "clock")
            }
            let colors = speakerColors(detail)
            let includesSystemSpeech = detail.includesSystemSpeech
            let placed = liveTasks
            ForEach(detail.sentences.indices, id: \.self) { index in
                let sentence = detail.sentences[index]
                sentenceView(
                    sentence, id: "confirmed:\(index)",
                    source: detail.captureID.flatMap { id in
                        sentence.n.map { SentenceRef(meetingID: id, n: $0) }
                    }, rows: placed.rows(at: sentence.n), provisional: false,
                    color: speakerColor(sentence.speaker, in: colors), includesSystemSpeech: includesSystemSpeech)
            }
            ForEach(detail.tail.indices, id: \.self) { index in
                let sentence = detail.tail[index]
                sentenceView(
                    sentence, id: "provisional:\(index)", source: nil, rows: [], provisional: true,
                    color: speakerColor(sentence.speaker, in: colors), includesSystemSpeech: includesSystemSpeech)
            }
            // Words still provisional at dispatch: shown here until their sentence is confirmed.
            let pending = placed.rows(after: detail.sentences.compactMap(\.n).max() ?? 0)
            ForEach(pending) { row in taskRow(row, placement: "live:pending") }
        } else if let latest = latestTranscript, !latest.text.isEmpty {
            Text(L10n.text("最近收到的一条转写", "Latest received transcript"))
                .font(.system(size: 13)).foregroundStyle(MainTheme.muted)
            sentenceView(
                .init(speaker: latest.speaker, text: latest.text), id: "latest", source: nil,
                rows: [], provisional: !latest.final, color: speakerColor(latest.speaker, in: nil))
            Text(PageText.time(Date(timeIntervalSince1970: latest.at / 1000)))
                .font(.system(size: 13)).monospacedDigit().foregroundStyle(MainTheme.muted)
        } else {
            Text(L10n.text("正在听，收到语音转写后会显示在这里。", "Listening. Transcribed speech will appear here."))
                .foregroundStyle(MainTheme.muted)
        }
        if details.unavailable {
            MainNotice(
                text: L10n.text("完整转写暂不可用，正在重试。", "Full transcript unavailable. Retrying."),
                symbol: "text.bubble")
        }
    }

    func taskRow(_ row: RecordTasks.Row, placement: String) -> some View {
        MainTaskCard(
            task: row.task, model: model, state: state, details: details,
            recordActions: recordActions, amended: row.amended, placement: placement, sourceLink: false)
    }

    func sentenceView(
        _ sentence: CaptureDetail.Sentence, id: String, source: SentenceRef?,
        rows: [RecordTasks.Row], provisional: Bool, color: Color, includesSystemSpeech: Bool = false
    ) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            // Words still being revised are told by their lighter text, not by a label.
            if let label = sentence.speakerLabel(includesSystemSpeech: includesSystemSpeech) {
                Text(label).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
            }
            Text(sentence.text)
                .font(state.liveTranscriptOpen ? .system(size: 18) : .system(size: 20, weight: .medium))
                .lineSpacing(6).textSelection(.enabled)
                .foregroundStyle(provisional ? MainTheme.muted : MainTheme.text)
            if !rows.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(rows) { row in
                        taskRow(row, placement: source.map { "live:\($0.n)" } ?? "live")
                    }
                }.padding(.top, 6)
            }
        }
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            source != nil && state.highlightedSource == source ? MainTheme.accentSoft : .clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
        // A numbered sentence is a scroll target for "view in record".
        .id(source.map(AnyHashable.init) ?? AnyHashable(id))
    }

    /// A speaker keeps the colour of their first appearance in this record. Built once per
    /// transcript update; speakers beyond the palette are left out and read as muted.
    func speakerColors(_ detail: CaptureDetail) -> [String: Color] {
        var colors: [String: Color] = [:]
        var seen = 0
        for sentences in [detail.sentences, detail.tail] {
            for sentence in sentences {
                guard let id = sentence.speaker, !id.isEmpty, colors[id] == nil else { continue }
                if seen >= MainTheme.speakers.count { return colors }
                colors[id] = MainTheme.speakers[seen]
                seen += 1
            }
        }
        return colors
    }

    /// Without a full transcript yet, the only speaker heard takes the first colour.
    func speakerColor(_ speaker: String?, in colors: [String: Color]?) -> Color {
        guard let speaker, !speaker.isEmpty else { return MainTheme.muted }
        guard let colors, !colors.isEmpty else { return MainTheme.speakers.first ?? MainTheme.muted }
        return colors[speaker] ?? MainTheme.muted
    }
}

/// The transcript of the capture under way, inside the stage. The first words start under
/// the title row, and the newest stay in view as more arrive; the oldest lines above fade under a
/// veil of the stage's own colour. Reading back up stops the following, and new sentences are counted on a
/// button that returns to the newest.
private struct LiveTranscript<Content: View>: View {
    /// Confirmed sentences so far, to count the ones that arrive while reading back.
    let sentences: Int
    @ViewBuilder let content: () -> Content
    @State private var following = true
    /// Sentences when following stopped.
    @State private var seen = 0
    @State private var above = false
    @State private var reading = false
    @ReduceMotion private var reduceMotion

    private struct Edges: Equatable {
        var above: Bool
        var atBottom: Bool
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    content()
                    Color.clear.frame(height: 15).id(Self.newest)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // The copy button keeps the lower right corner.
                .padding(.leading, 22).padding(.trailing, 200).padding(.top, 4)
            }
            .scrollIndicators(.never)
            // Short, it starts under the title row; opened, it starts at the newest line.
            .defaultScrollAnchor(.top, for: .alignment)
            .defaultScrollAnchor(.bottom, for: .initialOffset)
            // Only the reader moves it away from the bottom; following new lines does not count.
            .onScrollPhaseChange { _, phase in
                reading = phase == .interacting || phase == .tracking || phase == .decelerating
            }
            .onScrollGeometryChange(for: Edges.self) { geometry in
                Edges(
                    above: geometry.visibleRect.minY > 2,
                    atBottom: geometry.visibleRect.maxY >= geometry.contentSize.height - 6)
            } action: { _, edges in
                above = edges.above
                if edges.atBottom {
                    following = true
                } else if reading, following {
                    following = false
                    seen = sentences
                }
            }
            .onScrollGeometryChange(for: CGFloat.self) {
                $0.contentSize.height
            } action: {
                _, _ in
                // After this layout pass: a scroll asked for during it is dropped.
                if following { Task { @MainActor in showNewest(proxy) } }
            }
            .overlay(alignment: .top) {
                // Light enough that the oldest line still reads faintly under it.
                LinearGradient(
                    stops: [
                        .init(color: MainTheme.stage.opacity(0.72), location: 0),
                        .init(color: MainTheme.stage.opacity(0.42), location: 0.4),
                        .init(color: MainTheme.stage.opacity(0), location: 1),
                    ], startPoint: .top, endPoint: .bottom
                )
                .frame(height: 48).opacity(above ? 1 : 0).allowsHitTesting(false)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: above)
            }
            .overlay(alignment: .bottom) {
                if !following {
                    ZStack(alignment: .bottom) {
                        LinearGradient(
                            colors: [MainTheme.stage.opacity(0), MainTheme.stage],
                            startPoint: .top, endPoint: .bottom
                        )
                        .frame(height: 56).allowsHitTesting(false)
                        Button {
                            showNewest(proxy)
                        } label: {
                            Label(newestTitle, systemImage: "arrow.down")
                        }
                        .buttonStyle(PageButtonStyle(small: true)).padding(.bottom, 14)
                    }
                    .transition(.opacity)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: following)
        }
    }

    private static var newest: String { "live-transcript-newest" }

    private var newestTitle: String {
        let unseen = max(0, sentences - seen)
        return unseen > 0
            ? L10n.text("\(unseen) 句新内容", "\(unseen) new") : L10n.text("回到最新", "Jump to latest")
    }

    private func showNewest(_ proxy: ScrollViewProxy) {
        following = true
        withAnimation(reduceMotion ? nil : .easeOut(duration: 0.25)) {
            proxy.scrollTo(Self.newest, anchor: .bottom)
        }
    }
}

/// Copies the whole transcript, formatted only when asked for.
private struct CopyTranscriptButton: View {
    let text: () -> String
    @State private var copied = false

    var body: some View {
        Button {
            copied = CopyFeedback.copy(text())
        } label: {
            Label(
                copied ? CopyFeedback.confirmation : L10n.text("复制转写", "Copy transcript"),
                systemImage: copied ? "checkmark" : "square.on.square")
        }
        .buttonStyle(PageButtonStyle(small: true)).copyConfirmation($copied)
    }
}

/// Start or Stop. The shortcut that does the same from any app shows beside the label while the
/// pointer rests on the button, and not otherwise: someone who presses the key never needs it.
private struct CaptureButton: View {
    let active: Bool
    let unavailable: Bool
    let shortcut: String?
    let action: () -> Void
    @State private var hovering = false
    /// Start takes Stop's place, so a second press of Stop must not begin a recording.
    @State private var stoppedAt: Date?
    @ReduceMotion private var reduceMotion

    var body: some View {
        Button {
            if !active, let stoppedAt, Date().timeIntervalSince(stoppedAt) < 0.8 { return }
            action()
        } label: {
            HStack(spacing: 9) {
                RoundedRectangle(cornerRadius: active ? 2 : 4.5)
                    .fill(active ? MainTheme.stop : MainTheme.brandBright)
                    .frame(width: 9, height: 9)
                Text(active ? L10n.text("停止", "Stop") : L10n.text("开始", "Start"))
                    .font(.system(size: 14, weight: .semibold))
                if hovering, !unavailable, let shortcut {
                    Text(shortcut)
                        .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(MainTheme.muted).lineLimit(1).fixedSize()
                        .padding(.horizontal, 7).frame(height: 22)
                        .overlay(
                            RoundedRectangle(cornerRadius: 6).strokeBorder(MainTheme.strongLine)
                        )
                        .padding(.leading, 2).padding(.trailing, -6)
                        .transition(.opacity)
                        .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(CapturePillStyle(inset: 16))
        .overlay { Capsule(style: .circular).strokeBorder(MainTheme.text).opacity(hovering && !unavailable ? 1 : 0) }
        .focusEffectDisabled().disabled(unavailable)
        .opacity(unavailable ? 0.5 : 1)
        .onHover { hovering = $0 }
        .onChange(of: active) { _, active in stoppedAt = active ? nil : Date() }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: hovering)
        // The shortcut is still announced to people who cannot hover.
        .accessibilityHint(shortcut.map { L10n.text("快捷键：\($0)", "Shortcut: \($0)") } ?? "")
    }
}

/// Where the stage's words stand, for the dots behind them.
private struct StageCaption: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}
