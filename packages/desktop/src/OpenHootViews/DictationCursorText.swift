import AppKit
import Observation
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Where words can show beside a caret: in its line when nothing follows it, otherwise in a small
/// box under or over it. All in the screen's coordinates.
struct DictationCursorPlace: Equatable {
    enum Style: Equatable { case line, below, above }

    static let lines = 3
    /// Around a box, for its shadow.
    static let margin: CGFloat = 20
    let style: Style
    let textSize: CGFloat
    let lineHeight: CGFloat
    /// The room for a line of words, with the caret after it.
    let textWidth: CGFloat
    let window: CGRect

    static func padding(_ style: Style) -> CGSize {
        style == .line ? CGSize(width: 3, height: 3) : CGSize(width: 8, height: 4)
    }

    /// Nil when there is no room, or the caret is not on this screen.
    init?(caret: DictationCaret, screen: CGRect) {
        let frame = caret.frame
        guard screen.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
        textSize = min(21, max(13, (frame.height * 0.7).rounded()))
        lineHeight = max(frame.height, (textSize * 1.4).rounded())
        let words = CGFloat(Self.lines) * lineHeight

        let right = min(caret.field?.maxX ?? screen.maxX, screen.maxX)
        let half = lineHeight / 2
        if caret.atEnd, right - frame.minX >= 120, frame.midY + half - words >= screen.minY {
            style = .line
            let edge = Self.padding(.line)
            textWidth = min(560, right - frame.minX) - edge.width * 2
            window = CGRect(
                x: frame.minX - edge.width, y: frame.midY + half - words - edge.height,
                width: textWidth + edge.width * 2, height: words + edge.height * 2)
            return
        }
        let edge = Self.padding(.below)
        let size = CGSize(width: min(420, screen.width - 16), height: words + edge.height * 2)
        let gap: CGFloat = 7
        let y: CGFloat
        if frame.minY - gap - size.height >= screen.minY {
            style = .below
            y = frame.minY - gap - size.height
        } else if frame.maxY + gap + size.height <= screen.maxY {
            style = .above
            y = frame.maxY + gap
        } else {
            return nil
        }
        textWidth = size.width - edge.width * 2
        let x = max(screen.minX + 8, min(frame.minX - edge.width, screen.maxX - 8 - size.width))
        window = CGRect(origin: CGPoint(x: x, y: y), size: size).insetBy(dx: -Self.margin, dy: -Self.margin)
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

/// The words beside the caret, in a window that takes neither focus nor clicks. They are drawn, not
/// typed: the field gets the finished text at the end. Whenever the place becomes doubtful, the
/// words go on at the bottom of the screen for the rest of the dictation.
@MainActor
final class DictationCursorWindow {
    private let model: DictationModel
    private let stage: DictationBarStage
    /// Clicks on it do not count as going on elsewhere.
    private weak var bar: NSWindow?
    private let read: @MainActor () async -> DictationCaret?
    private let content = DictationCursorContent()
    private let panel: NSPanel
    private var following: String?
    private var watch: Task<Void, Never>?
    private var trail = DictationCaretTrail()
    private var monitors: [Any] = []
    private var observer: NSObjectProtocol?

    init(
        model: DictationModel, stage: DictationBarStage, bar: NSWindow, forceReduceMotion: Bool = false,
        read: @escaping @MainActor () async -> DictationCaret? = { await DictationCaret.read() }
    ) {
        self.model = model
        self.stage = stage
        self.bar = bar
        self.read = read
        panel = DictationBarController.overlay(size: CGSize(width: 10, height: 10))
        panel.level = .floating
        panel.setAccessibilityElement(false)
        let host = NSHostingView(
            rootView: DictationCursorView(model: model, content: content)
                .environment(\.forceReduceMotion, forceReduceMotion))
        host.sizingOptions = []
        panel.contentView = host
    }

    /// Starts and stops with the recording.
    func update() {
        guard !model.practice, model.phase == .listening || model.phase == .finishing,
            stage.display(of: model) == .cursor
        else { return stop() }
        guard following != model.id else { return }
        stop()
        start()
    }

    private func start() {
        following = model.id
        observeInput()
        watch = Task { [weak self, read] in
            while !Task.isCancelled {
                let caret = await read()
                guard !Task.isCancelled, let self else { return }
                self.look(caret)
                try? await Task.sleep(for: .milliseconds(160))
            }
        }
    }

    private func look(_ caret: DictationCaret?) {
        let before = trail.caret
        guard trail.look(caret) else { return lose() }
        guard let caret = trail.caret, caret != before else { return }
        let point = CGPoint(x: caret.frame.midX, y: caret.frame.midY)
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
            let place = DictationCursorPlace(caret: caret, screen: screen.visibleFrame)
        else { return lose() }
        // The words stand in someone else's document, so they follow the system's appearance. Only
        // OpenHoot's own windows are always light.
        let dark = !NSApp.isActive && UserDefaults.standard.string(forKey: "AppleInterfaceStyle") == "Dark"
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        content.place = place
        panel.setFrame(place.window, display: true)
        panel.orderFrontRegardless()
    }

    /// The words go to the bottom for the rest of this dictation.
    private func lose() {
        stage.lostCaret = following
        stop()
    }

    private func stop() {
        watch?.cancel()
        watch = nil
        following = nil
        trail = DictationCaretTrail()
        content.place = nil
        panel.orderOut(nil)
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors = []
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
    }

    /// A key, a click or another app in front: the caret is no longer where the words will go.
    private func observeInput() {
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        // A shortcut that is still held down repeats.
        func counts(_ event: NSEvent) -> Bool { event.type != .keyDown || !event.isARepeat }
        let global = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            if counts(event) { self?.lose() }
        }
        let local = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            if let self, counts(event), event.window !== self.bar { self.lose() }
            return event
        }
        monitors = [global, local].compactMap { $0 }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.lose() }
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
        if let place = content.place, !model.said.isEmpty {
            DictationCursorText(
                place: place, firm: model.firm, loose: model.loose, finishing: model.phase == .finishing)
        }
    }
}

/// The words, with the system's blue under them and a caret after them.
struct DictationCursorText: View {
    let place: DictationCursorPlace
    let firm: String
    let loose: String
    let finishing: Bool
    @Environment(\.colorScheme) private var scheme
    @ReduceMotion private var reduceMotion
    @State private var faded = false

    private var ink: Color { scheme == .dark ? .white : MainTheme.text }
    private var quiet: Color { scheme == .dark ? DictationBarColor.quiet : MainTheme.muted }
    private let blue = Color(nsColor: .systemBlue)

    var body: some View {
        let lines = DictationLines.wrap(
            firm: firm, loose: loose, size: place.textSize, width: place.textWidth - 16,
            last: DictationCursorPlace.lines)
        let edge = DictationCursorPlace.padding(place.style)
        let boxed = place.style != .line
        VStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
                HStack(spacing: finishing ? 3 : 1) {
                    (Text(verbatim: line.firm) + Text(verbatim: line.loose).foregroundStyle(quiet))
                        .font(.system(size: place.textSize)).foregroundStyle(ink)
                        .underline(true, color: blue.opacity(0.88)).lineLimit(1).fixedSize()
                    if line == lines.last { end }
                }
                .frame(height: place.lineHeight)
            }
        }
        .opacity(faded && finishing ? 0.45 : 1)
        .padding(.horizontal, edge.width).padding(.vertical, edge.height)
        .background {
            let outline = RoundedRectangle(cornerRadius: boxed ? 8 : 3)
            outline.fill(Color(nsColor: .textBackgroundColor))
                .shadow(color: .black.opacity(boxed ? 0.22 : 0), radius: 8, y: 3)
                .overlay {
                    // A shadow does not set dark apart from dark.
                    if boxed, scheme == .dark { outline.strokeBorder(DictationBarColor.edge) }
                }
        }
        .padding(boxed ? DictationCursorPlace.margin : 0)
        .frame(
            maxWidth: .infinity, maxHeight: .infinity, alignment: place.style == .above ? .bottomLeading : .topLeading
        )
        .accessibilityHidden(true)
        .onChange(of: finishing, initial: true) {
            guard finishing, !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.65).repeatForever(autoreverses: true)) { faded = true }
        }
    }

    @ViewBuilder private var end: some View {
        if finishing {
            HStack(spacing: 2) {
                ForEach(0..<3, id: \.self) { _ in Circle().fill(blue).frame(width: 3, height: 3) }
            }
        } else {
            Rectangle().fill(blue).frame(width: 2, height: place.textSize * 1.25)
        }
    }
}
