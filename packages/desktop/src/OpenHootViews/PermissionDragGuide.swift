import AppKit
import Observation
import OpenHootDesktop
import OpenHootInterface
import SwiftUI

/// Drag the running copy of OpenHoot into Accessibility or Screen & System Audio Recording.
/// The card follows System Settings and hides while another app is in front.
@MainActor
package final class PermissionDragGuide {
    private var panel: NSPanel?
    private var card: DragGuideCard?
    private var timer: Timer?
    /// The window frame the card was last placed beside, and since when it has held still.
    private var settingsFrame: CGRect?
    private var stillSince: Date?
    private var absentSince: Date?

    package init() {}

    static func needsGuide(
        for kind: PermissionKind, status: PermissionStatus, awaitingReopen: Set<PermissionKind>
    ) -> Bool {
        (kind == .accessibility || kind == .screenRecording)
            && status == .waiting && !awaitingReopen.contains(kind)
    }

    func show(for kind: PermissionKind, permissions: SystemPermissions, onBack: @escaping () -> Void) {
        dismiss()
        let waiting: @MainActor @Sendable () -> Bool = { [weak permissions] in
            guard let permissions else { return false }
            return Self.needsGuide(
                for: kind, status: permissions.status(kind), awaitingReopen: permissions.awaitingReopen)
        }
        guard waiting() else { return }
        let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        let card = DragGuideCard(kind: kind, name: name ?? "OpenHoot", icon: NSApp.applicationIconImage)
        card.onRelease = { [weak self, weak card, weak permissions] in
            guard let self, let card, self.card === card, waiting() else { return }
            permissions?.refreshAfterDrag()
        }
        let view = DragGuideCardView(card: card, dismiss: { [weak self] in self?.dismiss() }, back: onBack)
        let hosting = FirstMouseHostingView(rootView: view)
        hosting.setFrameSize(hosting.fittingSize)
        let panel = NSPanel(
            contentRect: CGRect(origin: .zero, size: hosting.fittingSize),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.contentView = hosting
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        self.panel = panel
        self.card = card
        let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }
            MainActor.assumeIsolated {
                guard let card = self.card else { return }
                card.updateDrag(
                    sessionInProgress: AppBundleDragView.sessionInProgress,
                    buttonDown: card.dragging && NSEvent.pressedMouseButtons & 1 != 0)
                // Leave the drag source in place until the pointer is released.
                guard !card.dragging else { return }
                if waiting() { self.step(for: kind) } else { self.dismiss() }
            }
        }
        // Common modes, so it keeps following while a drag is being tracked.
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func dismiss() {
        timer?.invalidate()
        timer = nil
        panel?.orderOut(nil)
        panel = nil
        card = nil
        settingsFrame = nil
        stillSince = nil
        absentSince = nil
    }

    /// A later visit to Settings might show an unrelated pane. End this Accessibility guide when
    /// the person leaves the window opened by OpenHoot, or when the window never appears.
    static func visitEnded(
        for kind: PermissionKind, hadWindow: Bool, absentFor: TimeInterval, settingsRunning: Bool
    ) -> Bool {
        if kind == .accessibility { return hadWindow || absentFor > 5 }
        return !settingsRunning && absentFor > 5
    }

    private func step(for kind: PermissionKind) {
        guard let panel, let card else { return }
        guard let frame = SystemSettingsWindow.frameInFront() else {
            if panel.isVisible {
                panel.orderOut(nil)
                card.shownAt = nil
            }
            let since = absentSince ?? .now
            absentSince = since
            if Self.visitEnded(
                for: kind, hadWindow: settingsFrame != nil, absentFor: Date.now.timeIntervalSince(since),
                settingsRunning: SystemSettingsWindow.isRunning)
            {
                dismiss()
            }
            return
        }
        absentSince = nil
        let moved = frame != settingsFrame
        if moved {
            settingsFrame = frame
            stillSince = .now
        }
        if card.shownAt == nil {
            // System Settings opens, resizes and moves to the pane first: appear once it holds still.
            guard !moved, let stillSince, Date.now.timeIntervalSince(stillSince) >= 0.25 else {
                return
            }
            card.shownAt = .now
            place(panel, card, beside: frame)
            panel.alphaValue = 0
            panel.orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                panel.animator().alphaValue = 1
            }
            return
        }
        if moved { place(panel, card, beside: frame) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func place(_ panel: NSPanel, _ card: DragGuideCard, beside settings: CGRect) {
        let screen =
            NSScreen.screens.first {
                $0.frame.contains(CGPoint(x: settings.midX, y: settings.midY))
            }
            ?? NSScreen.main
        let visible = screen?.visibleFrame ?? settings.insetBy(dx: -2000, dy: -2000)
        let (origin, edge) = DragGuidePlacement.place(
            panel.frame.size, beside: settings, within: visible)
        panel.setFrameOrigin(origin)
        if card.edge != edge { card.edge = edge }
    }
}

/// Where the card sits against the System Settings window, and so where the list is from it.
package enum DragGuideEdge: Equatable, Sendable {
    case below, right, left
    /// Over the bottom of the window, when no side of it has room.
    case inside

    var rotation: Angle {
        switch self {
        case .below, .inside: .zero
        case .right: .degrees(-90)
        case .left: .degrees(90)
        }
    }

    var destination: AppText {
        switch self {
        case .below, .inside: AppText("上方列表", "the list above")
        case .right: AppText("左侧列表", "the list on the left")
        case .left: AppText("右侧列表", "the list on the right")
        }
    }
}

package enum DragGuidePlacement {
    /// Between the window and the card.
    static let gap: CGFloat = 12
    /// Leave the shadow inside the transparent panel.
    static let inset: CGFloat = 16
    static let rowWidth: CGFloat = 460
    static let backColumn: CGFloat = 52

    /// Under the list (the pane right of the sidebar) when there is room, else beside the window,
    /// else over its bottom; always on the visible part of the screen.
    package static func place(_ size: CGSize, beside settings: CGRect, within visible: CGRect)
        -> (origin: CGPoint, edge: DragGuideEdge)
    {
        let sidebar = min(260, settings.width * 0.32)
        let listMidX = settings.minX + sidebar + (settings.width - sidebar) / 2
        func clampX(_ x: CGFloat) -> CGFloat {
            min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        }
        func clampY(_ y: CGFloat) -> CGFloat {
            min(max(y, visible.minY + 8), visible.maxY - size.height - 8)
        }
        // Centre the draggable row under the list. The Back button extends towards the sidebar.
        let alignedX = clampX(listMidX - (size.width + backColumn) / 2)
        let gap = Self.gap - Self.inset
        let below = settings.minY - gap - size.height
        if below >= visible.minY {
            return (CGPoint(x: alignedX, y: below), .below)
        }
        let right = settings.maxX + gap
        if right + size.width <= visible.maxX {
            return (CGPoint(x: right, y: clampY(settings.midY - size.height / 2)), .right)
        }
        let left = settings.minX - gap - size.width
        if left >= visible.minX {
            return (CGPoint(x: left, y: clampY(settings.midY - size.height / 2)), .left)
        }
        // Use all the space below Settings before covering any of its rows.
        return (CGPoint(x: alignedX, y: visible.minY + 8), .inside)
    }
}

@MainActor @Observable
final class DragGuideCard {
    let kind: PermissionKind
    let name: String
    let icon: NSImage
    var edge = DragGuideEdge.below
    private enum Drag { case ready, dragging, finishing, dropped }
    private var drag = Drag.ready
    var dragging: Bool { drag == .dragging }
    var dropped: Bool { drag == .dropped }
    @ObservationIgnored var onRelease: () -> Void = {}
    var shownAt: Date?

    init(kind: PermissionKind, name: String, icon: NSImage) {
        self.kind = kind
        self.name = name
        self.icon = icon
    }

    func beganDrag() { drag = .dragging }

    /// System Settings can hold the drop open during authorization. Restore the row and
    /// recheck access on release without telling AppKit to start another drag.
    func updateDrag(sessionInProgress: Bool, buttonDown: Bool) {
        if dragging && (!buttonDown || !sessionInProgress) {
            drag = sessionInProgress ? .finishing : .ready
            onRelease()
        } else if drag == .finishing && !sessionInProgress {
            drag = .ready
        } else if drag == .ready && sessionInProgress {
            // A new guide may open while the previous drop is still finishing.
            drag = .finishing
        }
    }

    func endedDrag(accepted: Bool) {
        let needsRefresh = dragging
        drag = accepted ? .dropped : .ready
        if needsRefresh { onRelease() }
    }

    func animationStart(reduceMotion: Bool) -> Date? {
        reduceMotion || drag != .ready ? nil : shownAt
    }

    /// Ease six points towards the list and back, then pause before the next nudge.
    static func arrowLift(at elapsed: TimeInterval) -> CGFloat {
        let phase = max(0, elapsed).truncatingRemainder(dividingBy: 1.6)
        guard phase < 0.8 else { return 0 }
        return 3 * (1 - cos(2 * .pi * phase / 0.8))
    }

    var caption: AppText {
        if drag == .finishing {
            return AppText(
                "请确认系统提示。列表中没有 \(name) 时，点「+」添加。",
                "Confirm any prompt. If \(name) is missing, use + to add it.")
        }
        if dropped {
            return AppText(
                "打开 \(name) 的开关，并按系统提示确认。",
                "Turn on \(name) and confirm if prompted.")
        }
        let list = edge.destination
        if kind == .screenRecording {
            return AppText(
                "将 \(name) 拖到\(list.chinese)，开启录屏权限",
                "Drag \(name) to \(list.english) to allow screen recording")
        }
        return AppText(
            "将 \(name) 拖到\(list.chinese)，开启辅助功能",
            "Drag \(name) to \(list.english) to enable Accessibility")
    }
}

/// Only the app row starts a drag. The instruction and Back button stay in place.
struct DragGuideCardView: View {
    let card: DragGuideCard
    var language = AppPreferences.language()
    let dismiss: () -> Void
    let back: () -> Void

    @State private var hoveringGuide = false
    @State private var hoveringRow = false
    @ReduceMotion private var reduceMotion

    private let panel = RoundedRectangle(cornerRadius: 18, style: .continuous)
    private let row = RoundedRectangle(cornerRadius: 8, style: .continuous)

    var body: some View {
        let backTitle = L10n.text("返回 \(card.name)", "Back to \(card.name)", language: language)
        HStack(alignment: .bottom, spacing: 0) {
            Button {
                dismiss()
                back()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(MainTheme.text)
                    .frame(width: 28, height: 28)
                    .background(MainTheme.active, in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .help(backTitle)
            .accessibilityIdentifier("permissions.guide.back")
            .accessibilityLabel(backTitle)
            .padding(.leading, 8)
            .frame(width: DragGuidePlacement.backColumn, height: 42, alignment: .leading)

            VStack(spacing: 6) {
                HStack(spacing: 0) {
                    if card.edge != .left { animatedArrow }
                    Text(card.caption.text(in: language))
                        .font(.system(size: 13))
                        .foregroundStyle(MainTheme.text)
                        .lineLimit(1).minimumScaleFactor(0.9)
                        .padding(.top, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityIdentifier("permissions.guide.instruction")
                    if card.edge == .left { animatedArrow }
                }
                appRow
            }
            .frame(width: DragGuidePlacement.rowWidth)
        }
        .padding(10)
        .padding(.bottom, 6)
        .background(MainTheme.side, in: panel)
        .overlay(panel.strokeBorder(MainTheme.strongLine, lineWidth: 0.5))
        .overlay(alignment: .topLeading) {
            Button(action: dismiss) {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 15))
                    .foregroundStyle(MainTheme.muted)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.text("隐藏引导", "Hide guide", language: language))
            .opacity(hoveringGuide && !card.dragging ? 1 : 0)
        }
        .onHover { hoveringGuide = $0 }
        .compositingGroup()
        .shadow(color: .black.opacity(0.18), radius: 8, y: 3)
        .padding(DragGuidePlacement.inset)
        .environment(\.colorScheme, .light)
        .accessibilityElement(children: .contain)
    }

    private var appRow: some View {
        let hint = L10n.text(
            "已在列表中？打开开关即可", "Already listed? Turn it on.", language: language)
        return HStack(spacing: 5) {
            Image(nsImage: card.icon).resizable().interpolation(.high).frame(width: 32, height: 32)
            Text(card.name).font(.system(size: 13)).foregroundStyle(MainTheme.text)
            Spacer(minLength: 0)
            if hoveringRow && !card.dropped && !card.dragging {
                Text(hint).font(.system(size: 12)).foregroundStyle(MainTheme.muted).padding(.trailing, 8)
            }
        }
        .padding(.horizontal, 5)
        .frame(height: 42)
        .background(MainTheme.panel, in: row)
        .overlay(row.strokeBorder(hoveringRow ? MainTheme.accent : MainTheme.strongLine))
        .opacity(card.dragging ? 0.55 : 1)
        .overlay {
            AppBundleDragArea(
                image: card.icon,
                began: card.beganDrag, ended: card.endedDrag)
        }
        .onHover { hoveringRow = $0 }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(card.name)
        .accessibilityHint(card.dropped ? card.caption.text(in: language) : hint)
        .accessibilityIdentifier("permissions.guide.app")
    }

    private var animatedArrow: some View {
        let start = card.animationStart(reduceMotion: reduceMotion)
        return TimelineView(.animation(minimumInterval: 1 / 60, paused: start == nil)) { timeline in
            let lift = start.map { DragGuideCard.arrowLift(at: timeline.date.timeIntervalSince($0)) } ?? 0
            // Rotate the motion along with the arrow when the panel sits beside Settings.
            arrow.offset(y: -lift).rotationEffect(card.edge.rotation)
        }
        .frame(width: 40, height: 32)
        .accessibilityHidden(true)
    }

    /// Keep the blue arrow legible on either appearance and against the window behind it.
    private var arrow: some View {
        let path = Path { path in
            path.addLines([
                CGPoint(x: 15, y: 4), CGPoint(x: 26, y: 15), CGPoint(x: 18, y: 15),
                CGPoint(x: 18, y: 28), CGPoint(x: 12, y: 28), CGPoint(x: 12, y: 15),
                CGPoint(x: 4, y: 15),
            ])
            path.closeSubpath()
        }
        return ZStack {
            path.stroke(.white, style: StrokeStyle(lineWidth: 8, lineJoin: .round))
            path.fill(.blue)
            path.stroke(.blue, style: StrokeStyle(lineWidth: 4, lineJoin: .round))
        }
        .frame(width: 30, height: 32)
        .compositingGroup()
        .shadow(color: .black.opacity(0.18), radius: 4, y: 2)
    }
}

private struct AppBundleDragArea: NSViewRepresentable {
    let image: NSImage
    let began: () -> Void
    let ended: (Bool) -> Void

    func makeNSView(context: Context) -> AppBundleDragView { AppBundleDragView() }

    func updateNSView(_ view: AppBundleDragView, context: Context) {
        let picture = image.copy() as? NSImage ?? image
        picture.size = CGSize(width: 56, height: 56)
        view.image = picture
        view.began = began
        view.ended = ended
    }
}

/// The panel never becomes active, so its first click has to reach the card.
private final class FirstMouseHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
