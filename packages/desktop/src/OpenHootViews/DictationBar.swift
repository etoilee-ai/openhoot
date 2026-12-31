import AppKit
import Observation
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// The capsule's window: bottom centre of the screen with the pointer, above the Dock. It never
/// takes focus or a click, so the field being typed into keeps them.
/// The capsule grows within a fixed transparent canvas, keeping its centre and shadow on screen.
@MainActor
package final class DictationBarController {
    /// The capsule with only a waveform, a spinner or an icon in it.
    package static let size = CGSize(width: 92, height: 36)
    static let maximumWidth: CGFloat = 300
    /// Room around the capsule for its caption and its shadow.
    private static let canvas = CGSize(width: maximumWidth + 32, height: 64)
    /// Space between the bar and the Dock or the bottom of the screen.
    static let margin: CGFloat = 18

    private let model: DictationModel
    private let panel: NSPanel

    private let cursor: DictationCursorWindow

    static func overlay(size: CGSize) -> NSPanel {
        let panel = NSPanel(
            contentRect: CGRect(origin: .zero, size: size),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The window would keep the shadow of the capsule's first width; the capsule draws its own.
        panel.hasShadow = false
        panel.level = .statusBar
        panel.collectionBehavior = [
            .canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle,
        ]
        panel.hidesOnDeactivate = false
        panel.canHide = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = true
        // The capsule only reports status. Approval stays beside the editor.
        panel.ignoresMouseEvents = true
        return panel
    }

    package init(model: DictationModel, meter: LevelMeter) {
        self.model = model
        panel = Self.overlay(size: Self.canvas)
        cursor = DictationCursorWindow(model: model)
        let host = NSHostingView(rootView: DictationBarView(model: model, meter: meter, cursor: cursor))
        host.sizingOptions = []
        panel.contentView = host
        follow()
    }

    /// Shows and hides the window with the bar.
    private func follow() {
        withObservationTracking {
            _ = model.visible
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.update()
                self?.follow()
            }
        }
    }

    private func update() {
        if model.phase != .listening { cursor.stop() }
        guard model.visible else {
            panel.orderOut(nil)
            return
        }
        guard !panel.isVisible else { return }
        let pointer = NSEvent.mouseLocation
        let screen =
            NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
            ?? NSScreen.screens.first
        guard let area = screen?.visibleFrame else { return }
        // The capsule sits centred in the canvas, so its bottom stays `margin` above the Dock.
        panel.setFrame(
            CGRect(
                x: area.midX - Self.canvas.width / 2,
                y: area.minY + Self.margin - (Self.canvas.height - Self.size.height) / 2,
                width: Self.canvas.width, height: Self.canvas.height), display: true)
        panel.orderFrontRegardless()
    }
}

/// The listening waveform can share a line with the current draft. Once listening ends, the
/// spinner, clipboard caption and other outcomes have the capsule to themselves.
struct DictationBarView: View {
    let model: DictationModel
    let meter: LevelMeter
    var cursor: DictationCursorWindow?
    var preference = SpeakingPreference()
    @ReduceMotion private var reduceMotion

    private static let background = Color(red: 24 / 255, green: 24 / 255, blue: 28 / 255)
        .opacity(0.94)
    private static let muted = Color.white.opacity(0.55)

    var body: some View {
        if model.visible {
            capsule
                .onChange(of: cursorSession, initial: true) { cursor?.follow(cursorSession) }
        }
    }

    private var cursorSession: String? {
        guard preference.display == .cursor, model.kind == .input, model.phase == .listening, !model.practice
        else { return nil }
        return model.id
    }

    private var capsule: some View {
        let showBelow = preference.display != .voice && cursor?.showing != model.id
        let caption = showBelow ? model.liveCaption : nil
        // Switch directly from the waveform to the labelled progress view.
        let animate =
            !reduceMotion && model.phase != .finishing && model.phase != .verifyingReview && model.phase != .reviewing
        return content(caption: caption)
            .padding(.horizontal, 14)
            .frame(
                minWidth: DictationBarController.size.width,
                maxWidth: DictationBarController.maximumWidth,
                minHeight: DictationBarController.size.height,
                maxHeight: DictationBarController.size.height
            )
            .background(Self.background, in: Capsule(style: .circular))
            .overlay(Capsule(style: .circular).strokeBorder(Color.white.opacity(0.13)))
            .shadow(color: .black.opacity(0.35), radius: 8, y: 3)
            .fixedSize()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(animate ? .easeOut(duration: 0.18) : nil, value: model.phase)
            .animation(animate ? .easeOut(duration: 0.2) : nil, value: caption)
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(model.spoken ?? "")
            .accessibilityValue(preference.display == .voice ? "" : model.liveCaption ?? "")
    }

    @ViewBuilder private func content(caption: String?) -> some View {
        switch model.phase {
        case .listening:
            HStack(spacing: 10) {
                TimelineView(.periodic(from: .now, by: 0.5)) { context in
                    Waveform(
                        meter: meter, active: true, weak: model.quiet(at: context.date),
                        listening: model.kind != .input)
                }
                if let caption {
                    CapsuleTranscript(text: caption)
                        .transition(.asymmetric(insertion: .opacity, removal: .identity))
                }
            }
        case .finishing where model.kind == .task || model.practice:
            ProgressView().controlSize(.small)
        // Keep the same progress view through recognition, insertion and review.
        case .finishing, .verifyingReview, .reviewing:
            status {
                if reduceMotion {
                    icon("text.magnifyingglass", .white)
                } else {
                    ProgressArc(color: .white).frame(width: 16, height: 16)
                }
            }
        case .reviewFailed, .polishFailed, .pasteUnconfirmed: status { icon("exclamationmark.circle", .white) }
        case .copied: status { icon("doc.on.clipboard", .white) }
        case .failed, .deliveryFailed: icon("exclamationmark.circle", Self.muted)
        case .unheard: status { EmptyView() }
        case .hidden: EmptyView()
        }
    }

    private func status<Symbol: View>(@ViewBuilder _ symbol: () -> Symbol) -> some View {
        HStack(spacing: 6) {
            symbol()
            if let caption = model.caption {
                Text(caption.text)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }
        }
    }

    private func icon(_ name: String, _ color: Color) -> some View {
        Image(systemName: name).font(.system(size: 14, weight: .semibold)).foregroundStyle(color)
    }
}

/// The text takes its natural width up to the room left by the waveform. Positioning the full
/// line inside that viewport keeps the latest words visible when the recognizer revises a draft.
private struct CapsuleTranscript: View {
    let text: String
    @ReduceMotion private var reduceMotion
    @State private var previous = ""

    var body: some View {
        let line = text.components(separatedBy: .newlines).joined(separator: " ")
        var prior = previous.makeIterator()
        let prefix = line.prefix { $0 == prior.next() }
        let fresh = line[prefix.endIndex...]
        let animate = !reduceMotion
        let glyphs = Text(verbatim: line)
            .keyframeAnimator(initialValue: 1.0, trigger: line) { _, opacity in
                Text(verbatim: String(prefix))
                    + Text(verbatim: String(fresh))
                    .foregroundColor(.white.opacity(animate ? opacity : 1))
            } keyframes: { _ in
                MoveKeyframe(0)
                LinearKeyframe(1, duration: 0.2)
            }
            .foregroundStyle(.white)
            .fixedSize()

        // Let the same SwiftUI font shape and measure the line. A separate NSString measurement
        // can drift by several pixels over CJK punctuation and font substitutions.
        Text(verbatim: line)
            .hidden()
            .overlay {
                ViewThatFits(in: .horizontal) {
                    glyphs
                    Color.clear
                        .overlay(alignment: .trailing) { glyphs }
                        .clipped()
                        .mask {
                            HStack(spacing: 0) {
                                LinearGradient(colors: [.clear, .white], startPoint: .leading, endPoint: .trailing)
                                    .frame(width: 42)
                                Rectangle()
                            }
                        }
                }
            }
            .font(.system(size: 13))
            .lineLimit(1)
            .onChange(of: line) { old, _ in previous = old }
    }
}
