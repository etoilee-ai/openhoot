import AppKit
import OpenHootDesktop
import OpenHootInterface
import QuartzCore
import SwiftUI

/// The desktop only supplies safe keycaps. A nil tap means no tap, an empty tap means private typing.
struct SkydiveKeyFeedback {
    private(set) var held = [String]()
    private(set) var tap: [String]?
    private(set) var recent = [[String]]()
    private(set) var revision: UInt = 0

    // A released chord and a quick shortcut both need time to read. Private typing only flashes an icon.
    var readableDuration: TimeInterval { tap?.isEmpty == false ? 1.5 : 0.46 }
    var visible: Bool { !held.isEmpty || tap != nil }

    mutating func update(_ event: SkydivePointerEvent) {
        revision &+= 1
        if event.kind == .key && event.held {
            recent.removeAll()
            tap = event.keys.isEmpty && !held.isEmpty ? held : nil
            held = event.keys
        } else {
            // Rapid taps and confirmed batch steps can arrive before the next display refresh.
            // Keep complete chords, and never build a transcript of private typing.
            if held.isEmpty, !event.keys.isEmpty, let tap, !tap.isEmpty {
                recent.append(tap)
                while recent.count > 3 || recent.reduce(event.keys.count, { $0 + $1.count }) > 6 {
                    recent.removeFirst()
                }
            } else {
                recent.removeAll()
            }
            tap = event.kind == .key ? event.keys : []
        }
    }

    mutating func expire(revision: UInt) -> Bool {
        guard self.revision == revision, tap != nil else { return false }
        recent.removeAll()
        tap = nil
        return true
    }
}

/// The strip can show three independent buttons and a wheel. A fast release
/// still leaves a readable down phase. Only real holds persist indefinitely.
struct SkydiveMouseFeedback {
    typealias Button = SkydivePointerEvent.Button
    enum Phase: Equatable {
        case down, held, up
        case wheel(String)
    }
    struct Badge: Identifiable {
        let id: Button?
        var phase: Phase
        var deadline: TimeInterval?
        var releasing = false
        var count = 0
        var drag = false
    }

    private static let pressDuration = 0.32
    private static let readableDuration = 1.5
    private(set) var badges = [Badge]()
    var deadline: TimeInterval? { badges.compactMap(\.deadline).min() }

    mutating func update(_ event: SkydivePointerEvent.Mouse, at now: TimeInterval) {
        advance(to: now)
        let badge: Badge
        let reveal = now + Self.pressDuration
        switch event {
        case .down(let button):
            badge = Badge(id: button, phase: .down, deadline: reveal)
        case .dragging(let button):
            if let index = badges.firstIndex(where: { $0.id == button }) { badges[index].drag = true }
            return
        case .up(let button):
            if let index = badges.firstIndex(where: { $0.id == button }) {
                if badges[index].phase == .down {
                    badges[index].releasing = true
                } else {
                    badges[index].phase = .up
                    badges[index].deadline = now + Self.readableDuration
                }
                return
            }
            badge = Badge(id: button, phase: .up, deadline: now + Self.readableDuration)
        case .click(let button, let count):
            // Multiple completed MCP steps can arrive in the same callback.
            // Native down/up pairs carry no count until their final summary.
            let prior = badges.first { $0.id == button && $0.phase == .down && $0.releasing }?.count ?? 0
            badge = Badge(
                id: button, phase: .down, deadline: reveal, releasing: true,
                count: prior + min(100, max(1, count)))
        case .drag(let button):
            badge = Badge(id: button, phase: .down, deadline: reveal, releasing: true, drag: true)
        case .wheel(let dx, let dy):
            let index = 4 + dx.signum() + dy.signum() * 3
            // With no reported direction, show the wheel without inventing an axis.
            var direction = ["↖", "↑", "↗", "←", "", "→", "↙", "↓", "↘"][index]
            if !direction.isEmpty, let prior = badges.first(where: { $0.id == nil }),
                let deadline = prior.deadline, deadline - now > Self.readableDuration - Self.pressDuration,
                case .wheel(let arrows) = prior.phase,
                !arrows.isEmpty
            {
                direction = arrows.last == direction.last ? arrows : String(arrows.suffix(2)) + direction
            }
            badge = Badge(id: nil, phase: .wheel(direction), deadline: now + Self.readableDuration)
        }
        if let index = badges.firstIndex(where: { $0.id == badge.id }) {
            badges[index] = badge
        } else {
            badges.append(badge)
        }
    }

    mutating func advance(to now: TimeInterval) {
        for index in badges.indices.reversed() {
            guard let deadline = badges[index].deadline, deadline <= now else { continue }
            if badges[index].phase != .down {
                badges.remove(at: index)
            } else if badges[index].releasing {
                badges[index].phase = .up
                badges[index].deadline = now + Self.readableDuration
            } else {
                badges[index].phase = .held
                badges[index].deadline = nil
            }
        }
    }
}

/// One click-through panel. Only its display clock waits for transitions.
@MainActor
final class SkydiveKeyOverlay {
    private var panel: SkydiveFeedbackPanel?
    private var refresh: Task<Void, Never>?
    private var keyDeadline: TimeInterval?
    private(set) var feedback = SkydiveKeyFeedback()
    private(set) var mouse = SkydiveMouseFeedback()

    // Cancelling a command detaches its release callback. Discard only a
    // live hold, leaving recent completed taps readable between commands.
    var hasPendingHold: Bool {
        !feedback.held.isEmpty
            || mouse.badges.contains {
                $0.phase == .held || ($0.phase == .down && !$0.releasing)
            }
    }

    func show(_ event: SkydivePointerEvent) {
        let now = CACurrentMediaTime()
        if let input = event.mouse { mouse.update(input, at: now) }
        if event.kind == .key || event.kind == .typing {
            feedback.update(event)
            keyDeadline = feedback.tap == nil ? nil : now + feedback.readableDuration
        }
        refresh?.cancel()
        // Coalesce events from the same dispatch. Never wait on input delivery.
        refresh = Task { [weak self] in
            while !Task.isCancelled, let delay = self?.tick() {
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }

    private func tick() -> TimeInterval? {
        let now = CACurrentMediaTime()
        if let keyDeadline, keyDeadline <= now {
            _ = feedback.expire(revision: feedback.revision)
            self.keyDeadline = nil
        }
        mouse.advance(to: now)
        guard feedback.visible || !mouse.badges.isEmpty else {
            if let layer = panel?.contentView?.layer, layer.animation(forKey: "release") == nil,
                !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            {
                let leave = CABasicAnimation(keyPath: "opacity")
                leave.duration = 0.16
                leave.fromValue = 1
                leave.toValue = 0
                leave.fillMode = .forwards
                leave.isRemovedOnCompletion = false
                layer.add(leave, forKey: "release")
                return leave.duration
            }
            hide()
            return nil
        }
        render()
        return [keyDeadline, mouse.deadline].compactMap { $0 }.min().map { $0 - now }
    }

    private func render() {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let width = min(560, visible.width)
        let frame = CGRect(x: visible.midX - width / 2, y: visible.minY + 22, width: width, height: 112)
        let panel = self.panel ?? SkydiveFeedbackPanel(frame: frame)
        self.panel = panel
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        let strip = SkydiveKeyStrip(state: feedback, mouse: mouse)
        let host: NSHostingView<SkydiveKeyStrip>
        if let view = panel.contentView as? NSHostingView<SkydiveKeyStrip> {
            host = view
            host.rootView = strip
        } else {
            host = NSHostingView(rootView: strip)
            host.sizingOptions = []
            host.wantsLayer = true
            panel.contentView = host
        }
        host.layer?.removeAnimation(forKey: "release")
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        refresh?.cancel()
        refresh = nil
        keyDeadline = nil
        feedback = SkydiveKeyFeedback()
        mouse = SkydiveMouseFeedback()
        panel?.orderOut(nil)
        panel = nil
    }
}

struct SkydiveKeyStrip: View {
    let state: SkydiveKeyFeedback
    let mouse: SkydiveMouseFeedback

    var body: some View {
        HStack(spacing: 10) {
            Text(verbatim: "OpenHoot")
                .font(.system(size: 12, weight: .semibold))
                .fixedSize()
                .padding(.leading, 3)
            if state.visible && !mouse.badges.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        keyboard
                        Rectangle().fill(.white.opacity(0.22)).frame(width: 1, height: 23)
                        buttons
                    }
                    VStack(alignment: .leading, spacing: 9) {
                        keyboard
                        buttons
                    }
                }
            } else if state.visible {
                keyboard
            } else {
                buttons
            }
        }
        .foregroundStyle(.white)
        .padding(.vertical, 7)
        .padding(.horizontal, 10)
        .background(.black.opacity(0.84), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.24), lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
        .padding(8)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
    }

    private var buttons: some View {
        HStack(spacing: 14) {
            ForEach(mouse.badges) { MouseBadge(badge: $0) }
        }
    }

    private var keyboard: some View {
        HStack(spacing: 5) {
            if !state.held.isEmpty {
                Text(L10n.text("按住", "Held"))
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.white.opacity(0.8))
                caps(state.held, pressed: true)
            }
            if let tap = state.tap {
                ForEach(state.recent.indices, id: \.self) { index in
                    caps(state.recent[index], pressed: false)
                        .opacity(0.75)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(.white.opacity(0.6))
                }
                if tap.isEmpty {
                    Image(systemName: "keyboard").font(.system(size: 19))
                        .frame(width: 36, height: 30)
                } else {
                    caps(tap, pressed: false)
                }
            }
        }
    }

    private func caps(_ keys: [String], pressed: Bool) -> some View {
        ForEach(keys.indices, id: \.self) { index in
            Text(verbatim: keys[index])
                .font(.system(size: keys[index].count > 1 ? 13 : 20, weight: .semibold))
                .frame(minWidth: 30, minHeight: 30)
                .padding(.horizontal, 2)
                .background {
                    if pressed {
                        LinearGradient(
                            colors: [OpenHootTint.start, OpenHootTint.mix(0.72)],
                            startPoint: .topLeading, endPoint: .bottomTrailing)
                    } else {
                        Color.white.opacity(0.16)
                    }
                }
                .clipShape(.rect(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.white.opacity(0.25), lineWidth: 1))
        }
    }
}

private struct MouseBadge: View {
    let badge: SkydiveMouseFeedback.Badge
    private var accent: Color {
        badge.phase == .up ? .white.opacity(0.72) : Color(red: 0.39, green: 0.8, blue: 1)
    }

    private var title: String {
        switch badge.id {
        case .left: L10n.text("左键", "Left")
        case .right: L10n.text("右键", "Right")
        case .middle: L10n.text("中键", "Middle")
        case nil: L10n.text("滚轮", "Scroll")
        }
    }

    private var status: String {
        switch badge.phase {
        case .down: badge.drag ? L10n.text("拖动", "Drag") : L10n.text("按下", "Down")
        case .held: badge.drag ? L10n.text("拖动中", "Dragging") : L10n.text("按住", "Held")
        case .up: releaseLabel
        case .wheel: ""
        }
    }

    private var releaseLabel: String {
        badge.drag ? L10n.text("拖动结束", "Drag ended") : L10n.text("松开", "Released")
    }

    var body: some View {
        HStack(spacing: 7) {
            if case .wheel(let direction) = badge.phase, !direction.isEmpty {
                Text(verbatim: direction).font(.system(size: direction.count > 1 ? 16 : 21, weight: .semibold))
                    .foregroundStyle(accent)
                    .padding(.horizontal, 4).frame(minWidth: 30, minHeight: 30)
                    .background(accent.opacity(0.16), in: .rect(cornerRadius: 7))
            } else {
                mouse
            }
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title).font(.system(size: 12, weight: .semibold))
                if !status.isEmpty {
                    // Reserve the release width to avoid shifting held keys when the button comes up.
                    Text(verbatim: releaseLabel).hidden()
                        .overlay(alignment: .leading) { Text(verbatim: status) }
                        .font(.system(size: 11, weight: .medium)).foregroundStyle(accent)
                }
            }
            if badge.count > 1 {
                Text(verbatim: "×\(badge.count)").font(.system(size: 12, weight: .bold)).monospacedDigit()
                    .padding(.horizontal, 4).padding(.vertical, 2)
                    .background(.white.opacity(0.15), in: .rect(cornerRadius: 5))
            }
        }
        .fixedSize()
        .accessibilityElement(children: .combine)
    }

    private var mouse: some View {
        ZStack(alignment: .top) {
            Color.white.opacity(0.12)
            HStack(spacing: 1) {
                Rectangle().fill(badge.id == .left ? accent : .white.opacity(0.12))
                Rectangle().fill(badge.id == .right ? accent : .white.opacity(0.12))
            }.frame(height: 14)
            Capsule().fill(badge.id == .middle || badge.id == nil ? accent : .black.opacity(0.7))
                .frame(width: 4, height: 9).padding(.top, 4)
        }
        .frame(width: 21, height: 30)
        .clipShape(Capsule())
        .overlay(Capsule().stroke(.white.opacity(0.5), lineWidth: 1))
        .accessibilityHidden(true)
    }
}
