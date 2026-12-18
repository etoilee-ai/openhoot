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

/// A separate, small, click-through panel keeps held keys visible even when the mouse is idle.
@MainActor
final class SkydiveKeyOverlay {
    private var panel: SkydiveFeedbackPanel?
    private var refresh: Task<Void, Never>?
    private(set) var feedback = SkydiveKeyFeedback()

    func show(_ event: SkydivePointerEvent) {
        feedback.update(event)
        refresh?.cancel()
        // Defer AppKit work until after the keyboard event has been dispatched.
        refresh = Task { [weak self] in
            guard !Task.isCancelled, let state = self?.feedback else { return }
            if state.held.isEmpty && state.tap == nil {
                self?.hide()
                return
            }
            let hold = state.readableDuration
            let fade = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0.0 : 0.16
            self?.render(state, hold: hold, fade: fade)
            guard state.tap != nil else { return }
            do { try await Task.sleep(for: .seconds(hold + fade)) } catch { return }
            guard !Task.isCancelled, let self, self.feedback.expire(revision: state.revision) else { return }
            if feedback.held.isEmpty {
                hide()
            } else {
                render(feedback, hold: 0, fade: 0)
            }
        }
    }

    private func render(_ state: SkydiveKeyFeedback, hold: TimeInterval, fade: TimeInterval) {
        guard let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let visible = screen.visibleFrame
        let width = min(440, visible.width)
        let frame = CGRect(x: visible.midX - width / 2, y: visible.minY + 22, width: width, height: 64)
        let panel = self.panel ?? SkydiveFeedbackPanel(frame: frame)
        self.panel = panel
        if panel.frame != frame { panel.setFrame(frame, display: false) }
        let strip = SkydiveKeyStrip(state: state)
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
        if state.held.isEmpty, fade > 0 {
            let leave = CABasicAnimation(keyPath: "opacity")
            leave.beginTime = CACurrentMediaTime() + hold
            leave.duration = fade
            leave.fromValue = 1
            leave.toValue = 0
            leave.fillMode = .forwards
            leave.isRemovedOnCompletion = false
            host.layer?.add(leave, forKey: "release")
        }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func hide() {
        refresh?.cancel()
        refresh = nil
        feedback = SkydiveKeyFeedback()
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct SkydiveKeyStrip: View {
    let state: SkydiveKeyFeedback

    var body: some View {
        HStack(spacing: 5) {
            Text(verbatim: "OpenHoot")
                .font(.system(size: 12, weight: .semibold))
                .padding(.horizontal, 4)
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
        .foregroundStyle(.white)
        .padding(.vertical, 6)
        .padding(.horizontal, 9)
        .background(.black.opacity(0.81), in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(.white.opacity(0.24), lineWidth: 1))
        .shadow(color: .black.opacity(0.16), radius: 4, y: 2)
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
