import AppKit
import OpenHootInterface
import SwiftUI

/// The helper can keep an entire utterance provisional until a pause. Use agreement
/// across distinct hypotheses for display only, before shortening a long line.
struct CaretDraftProgress {
    private var previous = ""
    private var stableCount = 0

    mutating func update(confirmed: String, provisional: String) -> CaretDraft? {
        let words = confirmed + provisional
        let known = confirmed.count
        var prior = previous.makeIterator()
        let agreed = words == previous ? stableCount : words.prefix { $0 == prior.next() }.count
        let next = max(known, agreed)
        let darkening = max(0, next - max(known, stableCount))
        previous = words
        stableCount = next
        let boundary = words.index(words.startIndex, offsetBy: next)
        return CaretDraft(
            confirmed: String(words[..<boundary]), provisional: String(words[boundary...]), darkening: darkening)
    }
}

struct CaretDraft: Equatable {
    let confirmed: String
    let provisional: String
    let darkening: Int

    init?(confirmed: String, provisional: String, darkening: Int = 0) {
        // Keep the word boundary, including a leading space in the tentative part.
        let prefix = Self.line(confirmed)
        let suffix = Self.line(provisional)
        guard !prefix.allSatisfy(\.isWhitespace) || !suffix.allSatisfy(\.isWhitespace) else { return nil }
        self.confirmed = suffix.isEmpty ? prefix.trimmingCharacters(in: .whitespaces) : prefix
        self.provisional = prefix.isEmpty ? suffix.trimmingCharacters(in: .whitespaces) : suffix
        self.darkening = min(darkening, self.confirmed.count)
    }

    private static func line(_ text: String) -> String {
        // Only the newest words can fit on one line.
        String(text.suffix(120)).components(separatedBy: .newlines).joined(separator: " ")
    }
}

struct CaretDraftBubble: View {
    static let inset: CGFloat = 7
    static let margin: CGFloat = 7
    let draft: CaretDraft
    var fontSize: CGFloat = 14

    @ReduceMotion private var reduceMotion

    var body: some View {
        let settled = Text(verbatim: String(draft.confirmed.dropLast(draft.darkening)))
        let changing = Text(verbatim: String(draft.confirmed.suffix(draft.darkening)))
        let pending = Text(verbatim: draft.provisional).foregroundColor(MainTheme.text.opacity(0.55))
        let animate = !reduceMotion && draft.darkening > 0
        Text(verbatim: draft.confirmed + draft.provisional)
            .keyframeAnimator(initialValue: 1.0, trigger: draft) { _, opacity in
                (settled + changing.foregroundColor(MainTheme.text.opacity(animate ? opacity : 1)) + pending)
                    .underline()
            } keyframes: { _ in
                MoveKeyframe(0.55)
                LinearKeyframe(1, duration: 0.2)
            }
            .foregroundStyle(MainTheme.text)
            .font(.system(size: fontSize))
            .lineLimit(1).truncationMode(.head)
            .padding(.horizontal, Self.inset).padding(.vertical, 3)
            .background(MainTheme.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(.black.opacity(0.06)) }
            .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
            .padding(Self.margin)
    }
}

/// The draft has no insertion or paste capability. Only a finished dictation reaches TextInsertion.
@MainActor
package final class CaretDraftController {
    private let enabled: () -> Bool
    private let render: (CaretDraft?, CGRect?) -> Void
    private var locate: (@MainActor () async -> CGRect?)?
    private var tracking: Task<Void, Never>?
    private var progress = CaretDraftProgress()
    private var draft: CaretDraft?

    package convenience init() {
        var panel: CaretDraftPanel?
        self.init(
            enabled: { AppPreferences.caretPreviewEnabled },
            render: { draft, rect in
                guard let draft, let rect,
                    let screen = NSScreen.screens.first(where: { $0.frame.intersects(rect) })
                else {
                    panel?.orderOut(nil)
                    panel = nil
                    return
                }
                if panel == nil { panel = CaretDraftPanel() }
                panel?.place(draft, at: rect, in: screen.visibleFrame)
                if panel?.isVisible == false { panel?.orderFrontRegardless() }
            })
    }

    init(enabled: @escaping () -> Bool, render: @escaping (CaretDraft?, CGRect?) -> Void) {
        self.enabled = enabled
        self.render = render
    }

    package func begin(at locate: @escaping @MainActor () async -> CGRect?) {
        end()
        self.locate = locate
    }

    package func update(confirmed: String, provisional: String) {
        guard let locate else { return }
        guard enabled() else { return end() }
        draft = progress.update(confirmed: confirmed, provisional: provisional)
        guard draft != nil else { return hide() }
        guard tracking == nil else { return }

        // Follow scrolling and cursor movement even between transcript updates. An old
        // Accessibility reply must never reopen the panel after cancellation or delivery.
        tracking = Task { [weak self] in
            while !Task.isCancelled {
                let rect = await locate()
                guard !Task.isCancelled, let self else { return }
                guard enabled() else { return end() }
                render(rect == nil ? nil : draft, rect)
                try? await Task.sleep(for: .milliseconds(140))
            }
        }
    }

    package func focusChanged() {
        // Drop the last frame immediately while waiting for the next focus check.
        render(nil, nil)
    }

    package func finishing() {
        guard let draft, !draft.provisional.isEmpty else { return }
        update(confirmed: draft.confirmed + draft.provisional, provisional: "")
    }

    private func hide() {
        tracking?.cancel()
        tracking = nil
        progress = CaretDraftProgress()
        draft = nil
        render(nil, nil)
    }

    package func end() {
        locate = nil
        hide()
    }
}

/// Keep the text aligned with the insertion point. Near the Dock use the line above instead.
@MainActor
final class CaretDraftPanel: NSPanel {
    private var host: NSHostingView<CaretDraftBubble>?
    private var measured: CGSize = .zero

    init() {
        super.init(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        hidesOnDeactivate = false
        canHide = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func place(_ draft: CaretDraft, at rect: CGRect, in area: CGRect) {
        if host?.rootView.draft != draft {
            let bubble = CaretDraftBubble(draft: draft)
            if let host {
                host.rootView = bubble
                measured = host.fittingSize
            } else {
                let host = NSHostingView(rootView: bubble)
                measured = host.fittingSize
                host.sizingOptions = [.intrinsicContentSize]
                contentView = host
                self.host = host
            }
        }
        let target = Self.placement(size: measured, at: rect, in: area)
        if frame != target { setFrame(target, display: true) }
    }

    static func placement(size: CGSize, at rect: CGRect, in area: CGRect) -> CGRect {
        let width = min(ceil(size.width), 440, area.width)
        let height = min(ceil(size.height), area.height)
        let margin = CaretDraftBubble.margin
        let x = rect.minX - CaretDraftBubble.inset - margin
        let below = rect.minY - 4 + margin - height
        let above = rect.maxY + 4 - margin
        let y = below >= area.minY ? below : above
        return CGRect(
            x: min(max(x.rounded(), area.minX), area.maxX - width),
            y: min(max(y.rounded(), area.minY), area.maxY - height), width: width, height: height)
    }
}
