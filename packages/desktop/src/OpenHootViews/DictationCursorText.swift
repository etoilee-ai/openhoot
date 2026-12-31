import AppKit
import Observation
import OpenHootDesktop
import OpenHootPresentation
import SwiftUI

/// Where words can show beside a caret: in its line when nothing follows it, otherwise in a small
/// box under or over it. All in the screen's coordinates.
struct DictationCursorPlace: Equatable {
    enum Style: Equatable { case line, below, above }

    /// Around a box, for its shadow.
    static let margin: CGFloat = 20
    let style: Style
    let textSize: CGFloat
    let lineHeight: CGFloat
    let window: CGRect

    static func padding(_ style: Style) -> CGSize {
        style == .line ? CGSize(width: 3, height: 3) : CGSize(width: 8, height: 4)
    }

    /// Nil when there is no room, or the caret is not on this screen.
    init?(caret: DictationCaret, screen: CGRect, avoiding bar: CGRect = .null) {
        let frame = caret.frame
        guard screen.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
        textSize = min(21, max(13, (frame.height * 0.7).rounded()))
        lineHeight = max(frame.height, (textSize * 1.4).rounded())

        guard screen.width >= 160 else { return nil }
        let right = min(caret.field?.maxX ?? screen.maxX, screen.maxX)
        let half = lineHeight / 2
        let inset = Self.padding(.line)
        let line = CGRect(
            x: frame.minX - inset.width, y: frame.midY - half - inset.height,
            width: min(560, right - frame.minX), height: lineHeight + inset.height * 2)
        if caret.atEnd, right - frame.minX >= 120, screen.contains(line), !bar.intersects(line) {
            style = .line
            window = line
            return
        }
        let edge = Self.padding(.below)
        let size = CGSize(width: min(420, screen.width - 16), height: lineHeight + edge.height * 2)
        let gap: CGFloat = 7
        let x = max(screen.minX + 8, min(frame.minX - edge.width, screen.maxX - 8 - size.width))
        let below = CGRect(origin: CGPoint(x: x, y: frame.minY - gap - size.height), size: size)
        let above = CGRect(origin: CGPoint(x: x, y: frame.maxY + gap), size: size)
        if screen.contains(below), !bar.intersects(below) {
            style = .below
            window = below.insetBy(dx: -Self.margin, dy: -Self.margin)
        } else if screen.contains(above), !bar.intersects(above) {
            style = .above
            window = above.insetBy(dx: -Self.margin, dy: -Self.margin)
        } else {
            return nil
        }
    }
}

/// The caret over several looks. One missing or moved look is common; three in a row are not.
struct DictationCaretTrail {
    static let patience = 3
    private(set) var caret: DictationCaret?
    private var misses = 0

    /// False once the caret cannot be followed.
    mutating func look(_ next: DictationCaret?) -> Bool {
        let steady =
            next.map { next in
                caret.map { abs($0.frame.minX - next.frame.minX) < 1 && abs($0.frame.minY - next.frame.minY) < 1 }
                    ?? true
            } ?? false
        misses = steady ? 0 : misses + 1
        if let next { caret = next }
        return misses < Self.patience
    }
}

/// The capsule continues to show the draft until a usable caret is available.
/// Losing the caret returns this recording to the capsule without changing the preference.
@MainActor
@Observable
final class DictationCursorWindow {
    private let model: DictationModel
    private let read: @MainActor () async -> DictationCaret?
    private(set) var showing: String?
    private var following: String?
    private var watch: Task<Void, Never>?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []
    private weak var bar: NSWindow?
    private var panel: NSPanel?
    private let content = DictationCursorContent()

    init(
        model: DictationModel, bar: NSWindow? = nil,
        read: @escaping @MainActor () async -> DictationCaret? = { await DictationCaret.read() }
    ) {
        self.model = model
        self.bar = bar
        self.read = read
    }

    func follow(_ session: String?) {
        guard following != session else { return }
        stop()
        guard let session, model.id == session, model.phase == .listening, model.kind == .input, !model.practice
        else { return }
        following = session
        observeInput()
        startWhenReady(session)
    }

    /// Some models only return text at release. Track focus, but skip AX calls until there is a draft.
    private func startWhenReady(_ session: String) {
        guard session == following, model.id == session, model.phase == .listening, watch == nil else { return }
        guard model.liveCaption != nil else {
            withObservationTracking {
                _ = model.liveCaption
            } onChange: { [weak self] in
                Task { @MainActor in self?.startWhenReady(session) }
            }
            return
        }
        watch = Task { [weak self, read] in
            var trail = DictationCaretTrail()
            while !Task.isCancelled {
                let caret = await read()
                guard !Task.isCancelled, let self, following == session else { return }
                guard model.id == session, model.phase == .listening, trail.look(caret) else { return stop() }
                if let caret {
                    guard show(caret, session: session) else { return stop() }
                } else {
                    hide()
                }
                try? await Task.sleep(for: .milliseconds(160))
            }
        }
    }

    private func show(_ caret: DictationCaret, session: String) -> Bool {
        let point = CGPoint(x: caret.frame.midX, y: caret.frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
            let place = DictationCursorPlace(caret: caret, screen: screen.visibleFrame, avoiding: bar?.frame ?? .null)
        else { return false }
        guard place != content.place else { return true }
        if panel == nil {
            let window = DictationBarController.overlay(size: place.window.size)
            window.level = .floating
            window.setAccessibilityElement(false)
            let host = NSHostingView(rootView: DictationCursorView(model: model, content: content))
            host.sizingOptions = []
            window.contentView = host
            panel = window
        }
        content.place = place
        panel?.setFrame(place.window, display: true)
        panel?.orderFrontRegardless()
        showing = session
        return true
    }

    private func hide() {
        guard showing != nil else { return }
        showing = nil
        content.place = nil
        panel?.orderOut(nil)
    }

    func stop() {
        guard following != nil else { return }
        watch?.cancel()
        watch = nil
        following = nil
        hide()
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observers.removeAll()
    }

    /// A key, a click or another app in front: the caret is no longer where the words will go.
    private func observeInput() {
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        // A shortcut that is still held down repeats.
        func counts(_ event: NSEvent) -> Bool { event.type != .keyDown || !event.isARepeat }
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            if counts(event) { self?.stop() }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if counts(event) { self?.stop() }
            return event
        }
        monitors = [global, local].compactMap { $0 }
        observers = DictationReviewWindow.focusChanges.map { name in
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
        }
    }
}

@MainActor
@Observable
final class DictationCursorContent {
    var place: DictationCursorPlace?
}

struct DictationCursorView: View {
    let model: DictationModel
    let content: DictationCursorContent

    var body: some View {
        if let place = content.place, let caption = model.liveCaption {
            let boxed = place.style != .line
            let edge = DictationCursorPlace.padding(place.style)
            let words = caption.suffix(512).split(whereSeparator: \.isNewline).joined(separator: " ")
            Text(verbatim: words)
                .font(.system(size: place.textSize))
                .foregroundStyle(Color(nsColor: .textColor))
                .underline(true, color: Color(nsColor: .systemBlue))
                .lineLimit(1).truncationMode(.head)
                .frame(minHeight: place.lineHeight, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, edge.width).padding(.vertical, edge.height)
                .background {
                    RoundedRectangle(cornerRadius: boxed ? 8 : 3)
                        .fill(Color(nsColor: .textBackgroundColor))
                        .shadow(color: .black.opacity(boxed ? 0.22 : 0), radius: 8, y: 3)
                }
                .padding(boxed ? DictationCursorPlace.margin : 0)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .accessibilityHidden(true)
        }
    }
}
