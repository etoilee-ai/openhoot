import AppKit
import OpenHootPresentation
import QuartzCore
import SwiftUI

struct WordCloudView: View {
    let model: DictionaryModel
    let drift: Bool
    let remove: (DictionaryModel.Term) -> Void
    @State private var lastTranslation = CGSize.zero

    var body: some View {
        let scale = model.camera.pillScale
        ZStack {
            WordCloudBackdrop(camera: model.camera).equatable()
            ForEach(Array(model.terms.enumerated()), id: \.element.id) { index, term in
                let hovered = model.hovered == term.id
                let highlight = model.highlight(term.id)
                WordCloudPill(
                    term: term.term, size: term.size, style: WordCloudPillStyle(heat: term.heat),
                    automatic: term.source == .automatic, highlight: highlight, hovered: hovered,
                    reduceMotion: model.reduceMotion, edit: { model.edit(term.id) }, remove: { remove(term) }
                )
                .equatable()
                .scaleEffect(scale)
                .frame(
                    width: (term.size.width + (hovered ? WordCloudPill.removeWidth : 0)) * scale,
                    height: term.size.height * scale
                )
                .contentShape(Capsule())
                .onHover { model.hover(term.id, $0) }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(term.term)
                .accessibilityValue(DictionaryText.origin(term.source))
                .accessibilityIdentifier("dictionary.entry.\(term.id)")
                .accessibilityAddTraits(.isButton)
                .accessibilityAction { model.edit(term.id) }
                .accessibilityAction(named: Text(DictionaryText.removeLabel(term.term))) { remove(term) }
                .position(model.screen(index))
                .zIndex(
                    hovered ? 300 : highlight == .landed ? 290 : 10 + (term.heat * 100).rounded())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 2.5)
                .onChanged { value in
                    let delta = CGVector(
                        dx: value.translation.width - lastTranslation.width,
                        dy: value.translation.height - lastTranslation.height)
                    lastTranslation = value.translation
                    model.drag(by: delta, at: value.location, time: value.time)
                }
                .onEnded { value in
                    lastTranslation = .zero
                    model.endDrag(time: value.time)
                }
        )
        .simultaneousGesture(
            MagnifyGesture()
                .onChanged { model.magnify($0.magnification, at: $0.startLocation) }
                .onEnded { _ in model.endMagnify() }
        )
        .pointerStyle(model.dragging ? .grabActive : .grabIdle)
        .background {
            WordCloudEvents(
                motion: model.motion(drift: drift),
                tick: { seconds in model.tick(seconds, drift: drift) },
                wheel: { model.wheel(deltaY: $0, pinch: false, at: $1) })
        }
    }
}

struct WordCloudPillStyle: Equatable {
    let fontSize: CGFloat
    let weight: CGFloat
    let paddingV: CGFloat
    let paddingH: CGFloat
    let tier: Int

    init(heat: Double) {
        fontSize = (CGFloat(11.8 + pow(heat, 1.15) * 6.8) * 10).rounded() / 10
        weight = CGFloat(420 + heat * 220).rounded()
        paddingV = CGFloat(4 + heat * 4).rounded()
        paddingH = CGFloat(10 + heat * 6).rounded()
        tier = [0.16, 0.42, 0.72].filter { heat >= $0 }.count
    }

    var nsFont: NSFont { NSFont.systemFont(ofSize: fontSize, weight: Self.fontWeight(weight)) }
    var kerning: CGFloat { -0.01 * fontSize }
    var lineHeight: CGFloat { max(fontSize * 1.45, 18) }

    var badgeWidth: CGFloat { ceil(fontSize) + 4 }

    static func size(_ term: String, _ heat: Double, automatic: Bool) -> CGSize {
        let style = WordCloudPillStyle(heat: heat)
        let text = NSAttributedString(string: term, attributes: [.font: style.nsFont, .kern: style.kerning])
        return CGSize(
            width: ceil(text.size().width) + 2 * style.paddingH + 2 + (automatic ? style.badgeWidth : 0),
            height: style.lineHeight + 2 * style.paddingV + 2)
    }

    private static func fontWeight(_ css: CGFloat) -> NSFont.Weight {
        let stops: [(css: CGFloat, weight: CGFloat)] = [(400, 0), (500, 0.23), (600, 0.3), (700, 0.4)]
        guard let upper = stops.indices.dropFirst().first(where: { css <= stops[$0].css }) else { return .bold }
        let (low, high) = (stops[upper - 1], stops[upper])
        return NSFont.Weight(rawValue: low.weight + (high.weight - low.weight) * (css - low.css) / (high.css - low.css))
    }
}

struct WordCloudPill: View, Equatable {
    static let removeWidth: CGFloat = 23

    let term: String
    let size: CGSize
    let style: WordCloudPillStyle
    let automatic: Bool
    let highlight: DictionaryModel.Highlight
    let hovered: Bool
    let reduceMotion: Bool
    var edit: () -> Void
    var remove: () -> Void

    nonisolated static func == (lhs: WordCloudPill, rhs: WordCloudPill) -> Bool {
        lhs.term == rhs.term && lhs.size == rhs.size && lhs.style == rhs.style && lhs.highlight == rhs.highlight
            && lhs.automatic == rhs.automatic && lhs.hovered == rhs.hovered && lhs.reduceMotion == rhs.reduceMotion
    }

    var body: some View {
        let look = WordCloudLook(tier: style.tier, highlight: highlight, hovered: hovered)
        HStack(spacing: 0) {
            HStack(spacing: 0) {
                if automatic {
                    Image(systemName: "sparkles").font(.system(size: style.fontSize * 0.85))
                        .foregroundStyle(MainTheme.accent)
                        .frame(width: style.badgeWidth, alignment: .leading)
                }
                Text(term).font(Font(style.nsFont as CTFont)).kerning(style.kerning).foregroundStyle(look.text)
                    .lineLimit(1).fixedSize()
            }
            .frame(width: size.width - 2 * style.paddingH - 2, height: size.height - 2 * style.paddingV - 2)
            .contentShape(Rectangle())
            .onTapGesture(perform: edit)
            .help(DictionaryText.origin(automatic ? .automatic : .manual))
            if hovered {
                WordCloudRemoveButton(term: term, action: remove).padding(.leading, 5)
            }
        }
        .padding(.horizontal, style.paddingH + 1).padding(.vertical, style.paddingV + 1)
        .background {
            Capsule().fill(look.fill)
                .shadow(color: MainTheme.text.opacity(look.shadowOpacity), radius: 4, y: 2)
        }
        .overlay(WordCloudPillBorder().fill(look.stroke, style: FillStyle(eoFill: true)))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: look)
    }
}

/// Drawing both edges together avoids seams beside the end caps at fractional zoom.
private struct WordCloudPillBorder: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: rect.height / 2)
        path.addPath(Path(roundedRect: rect.insetBy(dx: 1, dy: 1), cornerRadius: rect.height / 2 - 1))
        return path
    }
}

private struct WordCloudLook: Equatable {
    let fill: Color
    let stroke: Color
    let text: Color
    let shadowOpacity: Double

    init(tier: Int, highlight: DictionaryModel.Highlight, hovered: Bool) {
        if highlight == .landed || hovered {
            fill = MainTheme.accentSoft
            stroke = highlight == .landed ? MainTheme.accent : MainTheme.accent.opacity(0.35)
            text = MainTheme.accent
            shadowOpacity = 0.06
        } else {
            fill = tier >= 2 ? MainTheme.panel : MainTheme.side
            stroke = tier == 3 ? MainTheme.strongLine : MainTheme.line
            text = tier >= 2 ? MainTheme.text : MainTheme.muted
            shadowOpacity = tier == 3 ? 0.06 : 0
        }
    }
}

struct WordCloudRemoveButton: View {
    let term: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                .foregroundStyle(hovered ? MainTheme.danger : MainTheme.muted)
                .frame(width: 18, height: 18)
                .background(hovered ? MainTheme.danger.opacity(0.10) : .clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(DictionaryText.remove)
        .accessibilityLabel(DictionaryText.removeLabel(term))
    }
}

struct WordCloudBackdrop: View, Equatable {
    let camera: WordCloudCamera

    nonisolated static func == (lhs: WordCloudBackdrop, rhs: WordCloudBackdrop) -> Bool { lhs.camera == rhs.camera }

    var body: some View {
        Canvas { context, size in
            let center = camera.screen(.zero, in: size)
            let step = max(16, 30 * camera.zoom)
            var dots = Path()
            var y = center.y.truncatingRemainder(dividingBy: step) - step + step / 2
            while y < size.height + step {
                var x = center.x.truncatingRemainder(dividingBy: step) - step + step / 2
                while x < size.width + step {
                    dots.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2))
                    x += step
                }
                y += step
            }
            context.fill(dots, with: .color(MainTheme.strongLine.opacity(0.46)))
        }
        .background(MainTheme.stage.opacity(0.55))
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

struct WordCloudEvents: NSViewRepresentable {
    let motion: DictionaryModel.Motion
    let tick: (Double) -> Void
    let wheel: (Double, CGPoint) -> Void

    func makeNSView(context: Context) -> WordCloudEventView { WordCloudEventView() }

    func updateNSView(_ view: WordCloudEventView, context: Context) {
        view.tick = tick
        view.wheel = wheel
        view.motion = motion
    }
}

final class WordCloudEventView: NSView {
    var tick: (Double) -> Void = { _ in }
    var wheel: (Double, CGPoint) -> Void = { _, _ in }
    var motion = DictionaryModel.Motion.still {
        didSet { if motion != oldValue { schedule() } }
    }
    private var link: CADisplayLink?
    private var monitor: Any?
    private var last: CFTimeInterval?
    private var restoreBackgroundDrag = false

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if restoreBackgroundDrag { window?.isMovableByWindowBackground = true }
        restoreBackgroundDrag = false
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        guard let window else { return }
        // AppKit can start moving the window before the cloud's drag gesture reaches its threshold.
        // Keep title-bar dragging, and restore background dragging when the cloud leaves the window.
        restoreBackgroundDrag = window.isMovableByWindowBackground
        window.isMovableByWindowBackground = false
        let link = displayLink(target: self, selector: #selector(step))
        link.add(to: .main, forMode: .common)
        self.link = link
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, event.window === self.window, !self.isHiddenOrHasHiddenAncestor else { return event }
            let point = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(point) else { return event }
            self.wheel(-event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 40), point)
            return nil
        }
        schedule()
    }

    private func schedule() {
        guard let link else { return }
        if motion == .still { last = nil }
        link.isPaused = motion == .still
        link.preferredFrameRateRange =
            motion == .drifting ? CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30) : .default
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        let seconds = last.map { now - $0 } ?? 1.0 / 60
        last = now
        tick(seconds)
    }
}
