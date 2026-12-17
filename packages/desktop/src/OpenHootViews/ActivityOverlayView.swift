import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI

/// The island's outline, hung from the top centre of its frame: one body with straight sides, as wide at
/// the menu-bar line as at its bottom edge. With a notch, concave shoulders join it to the screen's top
/// edge and only the bottom corners are round. Without one it is a floating pill.
package struct ActivityOverlayShape: Shape {
    package var layout: ActivityOverlayLayout

    package var animatableData:
        AnimatablePair<
            AnimatablePair<CGFloat, CGFloat>,
            AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>>
        >
    {
        get {
            AnimatablePair(
                AnimatablePair(layout.width, layout.height),
                AnimatablePair(
                    layout.bottomRadius, AnimatablePair(layout.topRadius, layout.shoulder)))
        }
        set {
            layout.width = newValue.first.first
            layout.height = newValue.first.second
            layout.bottomRadius = newValue.second.first
            layout.topRadius = newValue.second.second.first
            layout.shoulder = newValue.second.second.second
        }
    }

    package func path(in rect: CGRect) -> Path {
        let top = rect.minY
        let bottom = top + layout.height
        let left = rect.midX - layout.width / 2
        let right = rect.midX + layout.width / 2
        if layout.topRadius > 0 {
            let radius = min(layout.topRadius, layout.height / 2)
            let lower = min(layout.bottomRadius, layout.height / 2)
            let radii = RectangleCornerRadii(
                topLeading: radius, bottomLeading: lower, bottomTrailing: lower, topTrailing: radius
            )
            return Path(
                roundedRect: CGRect(x: left, y: top, width: layout.width, height: layout.height),
                cornerRadii: radii, style: .continuous)
        }
        let shoulder = max(0, min(layout.shoulder, layout.height / 2))
        let radius = max(0, min(layout.bottomRadius, layout.height - shoulder, layout.width / 2))

        var path = Path()
        func corner(_ corner: CGPoint, to end: CGPoint, radius: CGFloat) {
            if radius > 0.01 {
                path.addArc(tangent1End: corner, tangent2End: end, radius: radius)
            } else {
                path.addLine(to: corner)
            }
        }
        path.move(to: CGPoint(x: left - shoulder, y: top))
        corner(CGPoint(x: left, y: top), to: CGPoint(x: left, y: top + shoulder), radius: shoulder)
        corner(
            CGPoint(x: left, y: bottom), to: CGPoint(x: left + radius, y: bottom), radius: radius)
        corner(
            CGPoint(x: right, y: bottom), to: CGPoint(x: right, y: bottom - radius), radius: radius)
        corner(
            CGPoint(x: right, y: top), to: CGPoint(x: right + shoulder, y: top), radius: shoulder)
        path.closeSubpath()
        return path
    }
}

package struct ActivityOverlayView: View {
    package let model: ActivityOverlayModel
    package let meter: LevelMeter
    private let actions: ConnectorActionQueue
    @AppStorage(AppPreferences.languageKey) private var language = AppPreferences.systemLanguage()

    @ReduceMotion private var reduceMotion
    /// The outline as drawn; follows `model.layout` through one spring per change.
    @State private var drawn: ActivityOverlayLayout

    package init(model: ActivityOverlayModel, meter: LevelMeter, actions: ConnectorActionQueue = ConnectorActionQueue())
    {
        self.actions = actions
        self.model = model
        self.meter = meter
        _drawn = State(initialValue: model.layout)
    }

    package var body: some View {
        // The first transcript can arrive before the island's opening spring starts. Do not
        // clip the live row to the previous (idle) notch while that animation catches up.
        let layout = model.showsSkydiveStatus ? model.layout : drawn
        let shape = ActivityOverlayShape(layout: layout)
        let notched = model.geometry.hasNotch
        ZStack(alignment: .top) {
            shape.fill(.black)
                .shadow(color: .black.opacity(layout.shadow), radius: 12, y: 4)
            VStack(spacing: 0) {
                // On an unobstructed display, the text fits between the indicators. A detail sheet
                // or confirmation uses the whole pill, starting at its top edge.
                if model.headerHeight > 0 || !(model.showsDetail || model.confirmingConnectorAction) {
                    IslandStatusRow(model: model)
                        .frame(
                            width: layout.width,
                            height: !notched && (model.showsRows || model.showsSkydiveTask)
                                ? model.layout.height : model.rowHeight)
                }
                // Text is laid out at the width its state settles at, never at the width of the moment:
                // a line that rewraps on every frame of the spring flickers.
                // A review folded away by hand leaves the island to the tasks until pointed at.
                if let review = actions.review, !actions.collapsed {
                    review.content.view
                        .frame(width: model.geometry.detailWidth, height: review.content.height)
                        .onAppear { actions.appeared(review.id) }
                        .onDisappear { actions.disappeared(review.id) }
                        .id(review.id)
                } else {
                    ZStack(alignment: .top) {
                        if notched {
                            GlanceLine(model: model).frame(
                                width: model.showsSkydiveTask ? model.geometry.hoverWidth : model.geometry.compactWidth)
                            Rows(model: model).frame(width: model.geometry.hoverWidth)
                        }
                        SheetView(model: model).frame(width: model.geometry.detailWidth)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .clipShape(shape)
        }
        .contentShape(shape)
        .onTapGesture { model.click() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.text("OpenHoot 活动浮层", "OpenHoot activity overlay"))
        .opacity(model.showsIsland ? 1 : 0)
        .allowsHitTesting(model.showsIsland && !model.showsSkydiveStatus)
        .accessibilityHidden(!model.showsIsland)
        .environment(\.colorScheme, .dark)
        .environment(\.locale, language.locale)
        .environment(\.replyMeter, meter)
        .id(language)
        .padding(.top, model.geometry.topInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onChange(of: model.layout) { old, new in
            if model.showsSkydiveStatus {
                drawn = new
            } else {
                withAnimation(Motion.between(old, new, reduceMotion: reduceMotion)) { drawn = new }
            }
        }
    }
}

/// Presence and task status share the top row. Only a hardware notch needs the centre kept clear.
private struct IslandStatusRow: View {
    package let model: ActivityOverlayModel

    @State private var ringSegments: [TaskRing.Segment] = []
    /// Keeps drawing the last icon while its wing fades out.
    @State private var presence: Presence?

    package var body: some View {
        let segments = TaskRing.latest(model.ringTasks, presentations: model.resultPhases)
        let shown = model.open ? nil : model.presence
        let notched = model.geometry.hasNotch
        HStack(spacing: notched ? 0 : 6) {
            if model.skydive.microphoneActive {
                Image(systemName: "mic.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.orange)
                    .frame(width: 22, height: 20)
                    .accessibilityLabel(L10n.text("Skydive 正在使用麦克风", "Skydive is using the microphone"))
            } else if notched || shown != nil {
                PresenceIcon(presence: shown ?? presence)
                    .modifier(Wing(visible: shown != nil, anchor: .trailing))
                    .fixedSize()
            }
            if notched || model.showsDetail || model.confirmingConnectorAction {
                Spacer(minLength: 0)
            } else if model.showsRows {
                Rows(model: model)
            } else if model.showsGlance {
                GlanceLine(model: model)
            }
            // Keeps drawing the last ring while its wing fades out.
            if notched || !segments.isEmpty {
                TaskRing(segments: segments.isEmpty ? ringSegments : segments)
                    .modifier(Wing(visible: !segments.isEmpty, anchor: .leading))
                    .fixedSize()
            }
        }
        .padding(.horizontal, 13)
        .onChange(of: segments, initial: true) { _, new in
            if !new.isEmpty { ringSegments = new }
        }
        .onChange(of: shown, initial: true) { _, new in
            if let new { presence = new }
        }
        .task(id: segments.isEmpty) {
            guard segments.isEmpty else { return }
            // Outlast the wing's exit animation, then drop the retained ring: a running segment
            // left behind would keep the hidden ring's timeline animating.
            do { try await Task.sleep(for: .seconds(0.2)) } catch { return }
            ringSegments = []
        }
        .task(id: shown == nil) {
            guard shown == nil else { return }
            // Likewise the eyes, whose blink would keep animating behind a hidden wing.
            do { try await Task.sleep(for: .seconds(0.2)) } catch { return }
            presence = nil
        }
    }
}

/// Two eyes that blink and glance about while OpenHoot looks, the OpenHoot pointer while it acts, an amber
/// hourglass while it waits for the person to stop using the computer (owner 2026-12-03).
private struct PresenceIcon: View {
    let presence: Presence?
    @ReduceMotion private var reduceMotion

    var body: some View {
        Group {
            switch presence {
            case .screen?, .looking?: eyes
            case .acting?:
                OpenHootPointerArrow()
                    .fill(
                        LinearGradient(
                            colors: [OpenHootTint.start, OpenHootTint.end], startPoint: .topLeading,
                            endPoint: .bottomTrailing)
                    )
                    .frame(width: 15 * OpenHootPointerArrow.aspect, height: 15)
                    .offset(x: 2)
            case .waiting?:
                Image(systemName: "hourglass")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Palette.running)
            case nil: EmptyView()
            }
        }
        .frame(width: 22, height: 20)
        .accessibilityHidden(true)
    }

    private var eyes: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion)) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            // A blink every few seconds, and the eyes drift a little to either side.
            let phase = time.truncatingRemainder(dividingBy: 3.4)
            let blink = reduceMotion || phase > 0.18 ? 1 : 1 - 0.85 * sin(.pi * phase / 0.18)
            let look = reduceMotion ? 0 : 1.5 * sin(2 * .pi * time / 5)
            HStack(spacing: 3.2) {
                ForEach(0..<2, id: \.self) { _ in
                    Ellipse()
                        .fill(
                            LinearGradient(
                                colors: [OpenHootTint.start, OpenHootTint.end], startPoint: .top,
                                endPoint: .bottom)
                        )
                        .frame(width: 6.4, height: 10.4)
                        .scaleEffect(x: 1, y: blink)
                }
            }
            .offset(x: look)
        }
    }
}

/// A wing's content grows out from the camera side as the island widens, and is gone before it narrows.
private struct Wing: ViewModifier {
    package let visible: Bool
    package let anchor: UnitPoint
    @ReduceMotion private var reduceMotion

    package func body(content: Content) -> some View {
        content
            .scaleEffect(visible || reduceMotion ? 1 : 0.5, anchor: anchor)
            .blur(radius: visible || reduceMotion ? 0 : 4)
            .opacity(visible ? 1 : 0)
            .animation(
                reduceMotion
                    ? Motion.reduced
                    : visible
                        ? .spring(response: 0.36, dampingFraction: 0.78).delay(0.06)
                        : .easeOut(duration: 0.14),
                value: visible
            )
            .accessibilityHidden(!visible)
    }
}

/// What shows under the notch row and when it may appear: after the outline has made room, never before.
package struct Reveal: ViewModifier {
    package let visible: Bool
    package var delay = 0.1
    @ReduceMotion private var reduceMotion

    package func body(content: Content) -> some View {
        content
            .scaleEffect(visible || reduceMotion ? 1 : 0.96, anchor: .top)
            .blur(radius: visible || reduceMotion ? 0 : 5)
            .opacity(visible ? 1 : 0)
            .animation(
                reduceMotion
                    ? Motion.reduced
                    : visible ? .easeOut(duration: 0.24).delay(delay) : .easeOut(duration: 0.1),
                value: visible
            )
            .allowsHitTesting(visible)
            .accessibilityHidden(!visible)
    }
}

/// The closed island's line under the notch: what the task in progress is doing, or what OpenHoot looks
/// at or does on this Mac. A spoken task's request never shows here; its capsule turns while it is
/// handled (owner 2026-12-05). Lines only fade, never slide, so a new progress line does not pull
/// the eye; the model holds each long enough to read.
private struct GlanceLine: View {
    package let model: ActivityOverlayModel

    private enum Line: Equatable {
        case progress(String)
        /// What OpenHoot looks at or does on this Mac, beside the icon in the left wing.
        case presence(String)

        /// What a change fades between.
        var identity: String {
            switch self {
            case .progress(let text): "progress:\(text)"
            case .presence(let text): "presence:\(text)"
            }
        }
    }

    /// Kept while the line fades out, so it never blanks before it leaves.
    @State private var retained: Line?
    @ReduceMotion private var reduceMotion
    private static let swap = AnyTransition.asymmetric(
        insertion: .opacity.animation(.easeOut(duration: 0.2).delay(0.1)),
        removal: .opacity.animation(.easeIn(duration: 0.1)))

    package var body: some View {
        if model.showsGlance && model.skydive.active {
            SkydiveStatusOverlay(session: model.skydive)
                .padding(.horizontal, model.geometry.hasNotch ? 16 : 0)
                .frame(maxWidth: .infinity)
                .frame(height: model.glanceHeight)
                .allowsHitTesting(false)
        } else {
            activity
        }
    }

    private var activity: some View {
        let visible = model.showsGlance
        let current =
            model.presenceLine.map { Line.presence($0) }
            ?? model.glance.map { Line.progress($0.line()) }
        let shown = visible ? current : retained
        return ZStack {
            switch shown {
            case .progress(let text)?, .presence(let text)?:
                Text(text).lineLimit(1).truncationMode(.tail)
                    .id(shown?.identity)
                    .transition(
                        model.skydive.active
                            ? .identity : (reduceMotion ? .opacity.animation(Motion.reduced) : Self.swap))
            case nil: EmptyView()
            }
        }
        .animation(
            model.skydive.active ? nil : (reduceMotion ? Motion.reduced : .easeOut(duration: 0.2)),
            value: shown?.identity
        )
        // Progress is a step dimmer than the hover overview's lines: it is read in passing, not on
        // purpose.
        .font(.system(size: 12))
        .foregroundStyle(Palette.text.opacity(0.85))
        .padding(.horizontal, model.geometry.hasNotch ? 16 : 0)
        .frame(maxWidth: .infinity)
        .frame(height: NotchGeometry.glanceLine)
        .opacity(visible ? 1 : 0)
        .animation(
            model.skydive.active
                ? nil
                : reduceMotion
                    ? Motion.reduced
                    : visible ? .easeOut(duration: 0.2).delay(0.08) : .easeOut(duration: 0.1),
            value: visible
        )
        .onChange(of: visible ? current : nil, initial: true) { _, new in
            // Session results are transient. Keep them out of the fade-out cache.
            if model.skydive.active { retained = nil } else if let new { retained = new }
        }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        // Read when focused, never announced: a label that changed with every step would talk over
        // the speaker.
        .accessibilityLabel(
            {
                switch shown {
                case .progress(let text)?: L10n.text("正在进行：\(text)", "In progress: \(text)")
                case .presence(let text)?: text
                case nil: ""
                }
            }()
        )
        .accessibilityHidden(!visible)
    }
}

/// Toast or hover overview. Keeps its last content while fading out, so closing never blanks the text first.
private struct Rows: View {
    package let model: ActivityOverlayModel

    private struct Shown: Equatable {
        var rows: [RowContent]
        var chevron: Bool
    }
    @State private var retained = Shown(rows: [], chevron: false)
    @State private var settled = false
    /// The old line leaves upward before the new one arrives from below, so two sentences never overlap.
    private static let swap = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .offset(y: 6)).animation(
            .easeOut(duration: 0.2).delay(0.09)),
        removal: .opacity.combined(with: .offset(y: -5)).animation(.easeIn(duration: 0.09)))
    @ReduceMotion private var reduceMotion

    package var body: some View {
        let visible = model.showsRows
        let current = Shown(rows: model.rows, chevron: model.showsChevron)
        let shown = visible ? current : retained
        // A lone line with nothing at its far end sits under the camera; the overview reads from the left.
        let centred = shown.rows.count == 1 && !shown.chevron
        VStack(spacing: 0) {
            ForEach(Array(shown.rows.enumerated()), id: \.element.identity) { index, row in
                HStack(spacing: 8) {
                    content(row, fills: !centred)
                    if shown.chevron, index == shown.rows.count - 1 {
                        StrokeIcon(glyph: .chevronDown).padding(.leading, -2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: centred ? .center : .leading)
                .frame(
                    height: index == 0 ? NotchGeometry.firstLine : NotchGeometry.nextLine,
                    alignment: index == 0 ? .center : .top
                )
                .transition(model.skydive.active ? .identity : (reduceMotion ? .opacity : Self.swap))
            }
        }
        // Lines swap with a transition only while the rows are showing; what was retained from the last
        // time must not be seen leaving when the island opens again.
        .animation(
            !settled || model.skydive.active ? nil : reduceMotion ? Motion.reduced : .easeOut(duration: 0.22),
            value: shown.rows.map(\.identity)
        )
        .onChange(of: visible) { _, now in settled = now }
        .font(.system(size: 13))
        .foregroundStyle(Palette.text)
        .padding(.horizontal, model.geometry.hasNotch ? 18 : 0)
        .frame(maxHeight: .infinity, alignment: .top)
        .modifier(Reveal(visible: visible))
        .onChange(of: visible ? current : nil, initial: true) { _, new in
            if model.skydive.active { retained = Shown(rows: [], chevron: false) } else if let new { retained = new }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(model.clickable ? .isButton : [])
        .accessibilityHint(
            model.opensMainWindow
                ? L10n.text("点按打开主界面", "Click to open the main window")
                : model.clickable ? L10n.text("点按查看详情", "Click to view details") : "")
    }

    @ViewBuilder
    private func content(_ content: RowContent, fills: Bool) -> some View {
        switch content {
        case .finished(let tone, let chip, let text):
            Chip(tone: tone, text: chip)
            line(text, fills: fills)
        case .running(let title, let startedAt):
            TaskRing(segments: TaskRing.spinner, size: 13, lineWidth: 2).frame(width: 14)
                .accessibilityHidden(true)
            line(title, fills: fills)
            Elapsed(startedAt: startedAt).font(.system(size: 11.5)).foregroundStyle(Palette.muted)
        case .transcript(let text, let speaker, let final):
            StrokeIcon(glyph: .microphone).frame(width: 14)
            if let label = SpeakerLabel.text(speaker) {
                Text(label).font(.system(size: 11, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(Palette.muted)
            }
            // The newest words are the ones being said, so a long sentence loses its start, not its end.
            // Words still being revised are dimmer than settled ones.
            Text(text).lineLimit(1).truncationMode(.head).frame(
                maxWidth: fills ? .infinity : nil, alignment: .leading
            )
            .foregroundStyle(final ? Palette.text : Palette.muted)
            .animation(.easeOut(duration: 0.2), value: final)
        case .quiet(let text):
            line(text, fills: fills).foregroundStyle(Palette.muted)
        case .hint(let text):
            StrokeIcon(glyph: .microphone, color: Palette.text).frame(width: 14)
            line(text, fills: fills)
        case .notice(let text, let action):
            line(text, fills: fills).foregroundStyle(Palette.text)
            if let action { actionLabel(action) }
        case .problem(let text, let action):
            StrokeIcon(glyph: .warning, color: Palette.failed)
            line(text, fills: fills).foregroundStyle(Palette.failed)
            if let action { actionLabel(action) }
        case .launch(let text, let ready):
            if ready {
                Chip(tone: .done, text: L10n.text("已就绪", "Ready"))
                line(text, fills: fills)
            } else {
                LaunchSpinner()
                line(text, fills: fills).foregroundStyle(Palette.muted)
            }
        }
    }

    private func actionLabel(_ action: String) -> some View {
        Text(action).font(.system(size: 11, weight: .medium)).foregroundStyle(.black)
            .padding(.horizontal, 8).frame(height: 20).background(Palette.text, in: Capsule())
            .fixedSize()
    }

    private func line(_ text: String, fills: Bool) -> some View {
        Text(text).lineLimit(1).truncationMode(.tail).frame(
            maxWidth: fills ? .infinity : nil, alignment: .leading)
    }
}

/// The launch's connecting arc: neutral, so it is never read as a running task's yellow ring. It
/// stands still under Reduce Motion.
private struct LaunchSpinner: View {
    @ReduceMotion private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { context in
            let period = 0.9
            let seconds = context.date.timeIntervalSinceReferenceDate
            let turn = reduceMotion ? 0 : seconds.truncatingRemainder(dividingBy: period) / period
            Circle()
                .trim(from: 0, to: 0.7)
                .stroke(Palette.muted, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(turn * 360))
        }
        .frame(width: 12, height: 12)
        .accessibilityHidden(true)
    }
}

/// Opaque in the middle, fading out over `length` at the given edges, so scrolled content does not end in a hard cut.
package struct EdgeFade: View {
    package let edges: Edge.Set
    package let length: CGFloat

    package var body: some View {
        GeometryReader { proxy in
            let horizontal = edges.contains(.leading) || edges.contains(.trailing)
            let extent = max(1, horizontal ? proxy.size.width : proxy.size.height)
            let fade = min(0.5, length / extent)
            let fadesStart = edges.contains(.leading) || edges.contains(.top)
            let fadesEnd = edges.contains(.trailing) || edges.contains(.bottom)
            LinearGradient(
                stops: [
                    .init(color: fadesStart ? .clear : .black, location: 0),
                    .init(color: .black, location: fade),
                    .init(color: .black, location: 1 - fade),
                    .init(color: fadesEnd ? .clear : .black, location: 1),
                ],
                startPoint: horizontal ? .leading : .top, endPoint: horizontal ? .trailing : .bottom
            )
        }
    }
}
