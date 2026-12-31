import AppKit
import OpenHootInterface
import OpenHootPresentation

/// One row of changed words and a fixed action for the entire dictation.
@MainActor
final class DictationCorrectionStrip: NSView {
    static let height: CGFloat = 32
    private static let text = NSColor(white: 0.96, alpha: 1)
    private static let mint = NSColor(srgbRed: 0.62, green: 0.94, blue: 0.79, alpha: 1)
    private static let quiet = NSColor(white: 0.78, alpha: 1)
    private static let surface = NSColor(srgbRed: 0.123, green: 0.132, blue: 0.15, alpha: 0.99)

    enum Action {
        case skip(Int)
        case approve, undo
    }
    enum Content {
        case review(DictationCorrections, copy: Bool)
        case preview(DictationCorrections)
        case applied(DictationCorrections, confirmed: Bool = true)
        case notice(String)
    }
    private enum PairStyle { case review, preview, applied }

    private let clicked: (Action) -> Void
    private let hovered: (Int?) -> Void
    private let language: AppLanguage
    private var groups: [(id: Int, rect: CGRect)] = []
    private(set) var originalMarks: [Int: NSView] = [:]
    private weak var words: NSView?
    private var tracking: NSTrackingArea?
    private var pointer: CGPoint?
    private var hoveredID: Int?
    private(set) var buttons: [NSButton] = []
    private(set) var scroll: NSScrollView?

    init(
        _ content: Content, maxWidth: CGFloat, language: AppLanguage = AppPreferences.language(),
        scrollOffset: CGFloat = 0, tabEnabled: Bool = false,
        hovered: @escaping (Int?) -> Void = { _ in },
        clicked: @escaping (Action) -> Void
    ) {
        self.clicked = clicked
        self.hovered = hovered
        self.language = language
        super.init(frame: .zero)
        appearance = NSAppearance(named: .darkAqua)
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        switch content {
        case .review(let batch, let copy):
            let label = copy ? local("复制修改稿", "Copy revision") : local("替换", "Replace")
            let action = makeButton(label, id: "approve", tabEnabled: tabEnabled && !copy) { clicked(.approve) }
            if batch.isPolish {
                setAccessibilityLabel(local("修改稿", "Revision"))
                let draft = batch.revised
                let prefix = draft.prefix(80)
                var excerpt = prefix.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if prefix.endIndex != draft.endIndex { excerpt += "…" }
                layoutMessage(excerpt, action: action, maxWidth: min(maxWidth, 420), detail: draft)
                return
            }
            layout(batch, style: .review, action: action, maxWidth: maxWidth, offset: scrollOffset)
        case .preview(let batch):
            setAccessibilityLabel(local("即将替换", "Upcoming replacements"))
            layout(batch, style: .preview, action: nil, maxWidth: maxWidth, offset: scrollOffset)
        case .applied(let batch, let confirmed):
            let undo = makeButton(local("撤销", "Undo"), id: "undo") { clicked(.undo) }
            setAccessibilityLabel(confirmed ? local("已替换", "Replaced") : local("撤销修改", "Undo changes"))
            layout(batch, style: .applied, action: undo, maxWidth: maxWidth, offset: scrollOffset)
        case .notice(let message):
            layoutMessage(message)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 15.5, yRadius: 15.5)
        Self.surface.setFill()
        shape.fill()
        NSColor.white.withAlphaComponent(0.15).setStroke()
        shape.lineWidth = 0.65
        shape.stroke()
    }

    private func local(_ chinese: String, _ english: String) -> String {
        L10n.text(chinese, english, language: language)
    }

    private static func run(
        _ text: String, _ color: NSColor, weight: NSFont.Weight = .regular
    ) -> NSAttributedString {
        NSAttributedString(
            string: text,
            attributes: [.font: NSFont.systemFont(ofSize: 12.5, weight: weight), .foregroundColor: color])
    }

    private func makeLabel(_ text: NSAttributedString) -> NSTextField {
        let label = NSTextField(labelWithAttributedString: text)
        label.lineBreakMode = .byClipping
        label.maximumNumberOfLines = 1
        label.sizeToFit()
        return label
    }

    private func layoutMessage(
        _ message: String, action: NSButton? = nil, maxWidth: CGFloat = .infinity, detail: String? = nil
    ) {
        let label = makeLabel(Self.run(message, Self.text))
        label.toolTip = detail
        label.lineBreakMode = .byTruncatingTail
        let trailing = action.map { $0.frame.width + 14 } ?? 14
        label.frame.size.width = min(label.frame.width, max(0, maxWidth - 14 - trailing))
        label.setFrameOrigin(NSPoint(x: 14, y: ((Self.height - label.frame.height) / 2).rounded()))
        addSubview(label)
        if let action {
            action.setFrameOrigin(NSPoint(x: label.frame.maxX + 10, y: 3))
            addSubview(action)
        }
        setFrameSize(NSSize(width: label.frame.maxX + trailing, height: Self.height))
    }

    private func makeButton(
        _ label: String, id: String, tabEnabled: Bool = false, action: @escaping () -> Void
    ) -> NSButton {
        let button = StripButton(label: label, primary: true, tabEnabled: tabEnabled, onClick: action)
        if tabEnabled {
            button.setAccessibilityHelp(local("按 Tab 键替换", "Press Tab to replace"))
        }
        button.setAccessibilityIdentifier(id)
        buttons.append(button)
        return button
    }

    private func layout(
        _ batch: DictationCorrections, style: PairStyle, action: NSButton?, maxWidth: CGFloat, offset: CGFloat
    ) {
        // Reserve Undo's exact width so neither the words nor the viewport move on confirmation.
        let trailing = action?.frame.width ?? StripButton.primaryWidth(local("撤销", "Undo"))
        let row = wordList(batch.wordPairs, style: style)
        words = row
        let available = maxWidth - trailing - 16
        let end: CGFloat
        if row.frame.width <= available {
            row.setFrameOrigin(NSPoint(x: 12, y: 0))
            addSubview(row)
            end = row.frame.maxX
        } else {
            end = addOverflow(row, width: available, offset: offset, paging: style == .review)
        }
        if let action {
            action.setFrameOrigin(NSPoint(x: end, y: 3))
            addSubview(action)
        } else {
            let progress = NSProgressIndicator()
            progress.style = .spinning
            progress.controlSize = .small
            progress.sizeToFit()
            progress.setFrameOrigin(
                NSPoint(x: end + (trailing - progress.frame.width) / 2, y: (Self.height - progress.frame.height) / 2))
            progress.setAccessibilityElement(false)
            addSubview(progress)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { progress.startAnimation(nil) }
        }
        setFrameSize(NSSize(width: end + trailing + 4, height: Self.height))
    }

    /// Keep the source word identifiable even when the editor cannot locate it.
    func markUnlocatedWords(except located: Set<Int>) {
        for (id, mark) in originalMarks { mark.isHidden = located.contains(id) }
    }

    private func wordList(_ edits: [DictationCorrections.WordPair], style: PairStyle) -> NSView {
        let row = NSView()
        var x: CGFloat = 0
        for change in edits {
            if x > 0 {
                let rule = NSBox(frame: NSRect(x: x + 2, y: 10, width: 1, height: 12))
                rule.boxType = .separator
                row.addSubview(rule)
                x += 11
            }
            let pair = NSMutableAttributedString(attributedString: Self.run(change.original, Self.quiet))
            if style == .applied {
                pair.addAttribute(
                    .strikethroughStyle, value: NSUnderlineStyle.single.rawValue,
                    range: NSRange(location: 0, length: pair.length))
            }
            let mark = NSView(frame: CGRect(x: x - 1, y: 6, width: ceil(pair.size().width) + 6, height: 20))
            mark.wantsLayer = true
            mark.layer?.cornerRadius = 4
            mark.layer?.backgroundColor = Self.mint.withAlphaComponent(0.13).cgColor
            mark.setAccessibilityElement(false)
            mark.isHidden = true
            originalMarks[change.id] = mark
            row.addSubview(mark)
            pair.append(Self.run(" → ", Self.quiet.withAlphaComponent(0.72)))
            pair.append(Self.run(change.replacement, Self.mint, weight: .medium))
            let label = makeLabel(pair)
            label.setFrameOrigin(NSPoint(x: x, y: ((Self.height - label.frame.height) / 2).rounded()))
            row.addSubview(label)
            var end = label.frame.maxX + 6
            if style == .review {
                let skip = StripButton(label: "×") { [weak self] in
                    self?.point(at: nil)
                    self?.clicked(.skip(change.id))
                }
                let title = local("保留“\(change.original)”", "Keep “\(change.original)”")
                skip.toolTip = title
                skip.setAccessibilityLabel(title)
                skip.setAccessibilityIdentifier("skip.\(change.id)")
                skip.setFrameOrigin(NSPoint(x: label.frame.maxX, y: 4))
                row.addSubview(skip)
                buttons.append(skip)
                end = skip.frame.maxX
            }
            groups.append((change.id, CGRect(x: x, y: 0, width: end - x, height: Self.height)))
            x = end
        }
        row.setFrameSize(NSSize(width: x + 2, height: Self.height))
        return row
    }

    // One area spans the words and their Keep buttons. Use the document coordinates
    // again after a scroll because the pointer may still be over the same screen pixel.
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        guard !groups.isEmpty else { return }
        let area = NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
            owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
        if let window, window.isVisible { point(at: convert(window.mouseLocationOutsideOfEventStream, from: nil)) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { point(at: nil) }
    }

    override func mouseEntered(with event: NSEvent) { point(at: convert(event.locationInWindow, from: nil)) }
    override func mouseMoved(with event: NSEvent) { point(at: convert(event.locationInWindow, from: nil)) }
    override func mouseExited(with event: NSEvent) { point(at: nil) }

    private func point(at location: CGPoint?) {
        pointer = location
        var id: Int?
        if let location, let words, bounds.contains(location), scroll?.frame.contains(location) != false {
            let point = words.convert(location, from: self)
            id = groups.first { $0.rect.contains(point) }?.id
        }
        guard id != hoveredID else { return }
        hoveredID = id
        hovered(id)
    }

    @objc private func scrolled(_ notification: Notification) { point(at: pointer) }

    /// Prefer whole suggestions on each page. An unusually long pair can span
    /// several overlapping pages, including the trailing Keep button.
    private func pageStops(width: CGFloat, end: CGFloat) -> [CGFloat] {
        var x: CGFloat = 0
        var stops: [CGFloat] = [0]
        let step = width - min(24, width / 3)
        for (_, group) in groups where group.maxX > x + width {
            if group.minX > x {
                x = min(end, group.minX)
                stops.append(x)
            }
            while x < end, group.maxX > x + width {
                x = min(end, x + step, group.maxX - width + 2)
                stops.append(x)
            }
        }
        return stops
    }

    private func addOverflow(_ words: NSView, width: CGFloat, offset: CGFloat, paging: Bool) -> CGFloat {
        let frame = NSRect(x: paging ? 27 : 12, y: 0, width: max(1, width - (paging ? 39 : 0)), height: Self.height)
        let viewport = paging ? NSScrollView(frame: frame) : PairScrollView(frame: frame)
        viewport.drawsBackground = false
        viewport.hasHorizontalScroller = false
        viewport.hasVerticalScroller = false
        viewport.documentView = words
        addSubview(viewport)
        scroll = viewport
        viewport.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled(_:)), name: NSView.boundsDidChangeNotification,
            object: viewport.contentView)
        let end = words.frame.width - viewport.frame.width
        if offset > 0 { words.scroll(NSPoint(x: min(end, offset), y: 0)) }
        for case let label as NSTextField in words.subviews { label.toolTip = label.stringValue }
        guard paging else { return viewport.frame.maxX }
        let stops = pageStops(width: viewport.frame.width, end: end)
        for forward in [false, true] {
            let control = StripButton(label: forward ? "›" : "‹") { [weak viewport, weak words] in
                guard let viewport, let words else { return }
                let left = viewport.documentVisibleRect.minX
                let x = forward ? stops.first { $0 > left + 0.5 } ?? end : stops.last { $0 < left - 0.5 } ?? 0
                words.scroll(NSPoint(x: x, y: 0))
            }
            control.setAccessibilityLabel(
                forward ? local("下一组", "Next suggestions") : local("上一组", "Previous suggestions"))
            control.setFrameOrigin(NSPoint(x: forward ? viewport.frame.maxX : 3, y: 4))
            addSubview(control)
        }
        return viewport.frame.maxX + 24
    }
}

/// Preview and confirmation have no paging buttons. A vertical mouse wheel should
/// reach the same words as a horizontal trackpad gesture without moving the editor.
private final class PairScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard let documentView else { return }
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        let delta = abs(dx) > abs(dy) ? dx : dy
        let distance = delta * (event.hasPreciseScrollingDeltas ? 1 : horizontalLineScroll)
        let end = documentView.frame.width - documentVisibleRect.width
        documentView.scroll(NSPoint(x: max(0, min(end, documentVisibleRect.minX - distance)), y: 0))
    }
}

/// Non-activating panels need to accept the very first click, including when another app is key.
private final class StripButton: NSButton {
    private let onClick: () -> Void
    private let primary: Bool
    private let tabEnabled: Bool
    private static let tabWidth: CGFloat = 28
    private var hovered = false { didSet { needsDisplay = true } }
    private var tracking: NSTrackingArea?
    private static let primaryFont = NSFont.systemFont(ofSize: 12, weight: .medium)

    static func primaryWidth(_ label: String) -> CGFloat {
        ceil((label as NSString).size(withAttributes: [.font: primaryFont]).width) + 20
    }

    init(label: String, primary: Bool = false, tabEnabled: Bool = false, onClick: @escaping () -> Void) {
        self.onClick = onClick
        self.primary = primary
        self.tabEnabled = tabEnabled
        super.init(frame: .zero)
        isBordered = false
        focusRingType = .none
        title = label
        font = primary ? Self.primaryFont : NSFont.systemFont(ofSize: 14)
        let extra = tabEnabled ? Self.tabWidth : 0
        setFrameSize(
            primary ? NSSize(width: Self.primaryWidth(label) + extra, height: 26) : NSSize(width: 24, height: 24))
        target = self
        action = #selector(trigger)
        setAccessibilityLabel(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }
    @objc private func trigger() { onClick() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self, userInfo: nil)
        tracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }
    override func draw(_ dirtyRect: NSRect) {
        let hot = hovered || isHighlighted
        if primary || hot {
            let rect = primary ? bounds : bounds.insetBy(dx: 2, dy: 2)
            let radius = rect.height / 2
            let fill: NSColor =
                primary
                ? NSColor(white: 1, alpha: isHighlighted ? 0.72 : hot ? 1 : 0.94)
                : NSColor.white.withAlphaComponent(0.14)
            fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
        let ink = NSColor(white: primary ? 0.10 : hot ? 1 : 0.68, alpha: 1)
        let value = NSAttributedString(string: title, attributes: [.font: font!, .foregroundColor: ink])
        let size = value.size()
        let width = bounds.width - (tabEnabled ? Self.tabWidth : 0)
        value.draw(
            at: NSPoint(
                x: ((width - size.width) / 2).rounded(), y: ((bounds.height - size.height) / 2).rounded()))
        if tabEnabled {
            let rect = CGRect(x: width - 3, y: 5, width: 24, height: 16)
            NSColor.black.withAlphaComponent(0.09).setFill()
            NSBezierPath(roundedRect: rect, xRadius: 4, yRadius: 4).fill()
            let key = NSAttributedString(
                string: "Tab",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 10, weight: .medium),
                    .foregroundColor: NSColor(white: 0.28, alpha: 1),
                ])
            let size = key.size()
            key.draw(at: CGPoint(x: (rect.midX - size.width / 2).rounded(), y: (rect.midY - size.height / 2).rounded()))
        }
    }
}
