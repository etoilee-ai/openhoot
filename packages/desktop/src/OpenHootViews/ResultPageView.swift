import AppKit
import Observation
import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPageRendering
import OpenHootPresentation
import SwiftUI
import WebKit

/// What the result window shows. The window makes every change; the views only read it.
@MainActor @Observable
package final class ResultTabsState {
    package var tabs = ResultTabs<TaskResultID>()
    /// The live strip's offset, including manual scrolling, for the animation toolbar snapshot.
    @ObservationIgnored package var tabScrollOffset: CGFloat = 0
    /// Tabs completed while the person was typing elsewhere, not yet looked at.
    package var unseen: Set<TaskResultID> = []
    /// Pages laid out in the window: the open tabs and requested pages still waiting for content,
    /// so a page measures its height at the window's width before its tab appears.
    package var mounted: [ResultPageSession] = []
    package var viewportHeight: CGFloat = 0
    /// Once the user sets the height, pages fill the window and scroll inside it instead of
    /// keeping the fixed measuring viewport that lets the window follow the content height.
    package var fillsWindow = false
    /// Each page's saved rating of its task revision, set only from core task snapshots: an unsaved
    /// choice or one for an outdated revision never shows as selected.
    package var feedback: [TaskResultID: TaskFeedbackChoice] = [:]

    package func session(_ id: TaskResultID?) -> ResultPageSession? {
        mounted.first { $0.id == id }
    }
}

/// Every result page in one window: a light tab bar with the window's actions, and the shown page.
package struct ResultTabsView: View {
    package let state: ResultTabsState
    package let actions: ResultTabActions

    package var body: some View {
        VStack(spacing: 0) {
            ResultTabBar(state: state, actions: actions)
            GeometryReader { geometry in
                ZStack(alignment: .top) {
                    ForEach(state.mounted, id: \.id) { session in
                        if let renderer = session.loader?.renderer {
                            let shown = session.id == state.tabs.active
                            HTMLPageView(renderer: renderer)
                                .frame(
                                    width: geometry.size.width,
                                    height: state.fillsWindow
                                        ? geometry.size.height : state.viewportHeight
                                )
                                .opacity(shown ? 1 : 0)
                                .zIndex(shown ? 1 : 0)
                                .allowsHitTesting(shown)
                                .accessibilityHidden(!shown)
                        }
                    }
                }
                .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
                .clipped()
            }
        }
        .background(Color.black)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .ignoresSafeArea()
    }
}

package struct ResultTabActions {
    package var select: (TaskResultID) -> Void
    package var close: (TaskResultID) -> Void
    package var closeAll: () -> Void
    /// Copies the shown page as one image; false when no image could be made.
    package var copyImage: () async -> Bool
    /// The user rated the shown page's task revision; the core saves it.
    package var rate: (TaskResultID, TaskFeedbackChoice) -> Void
}

/// Tabs on the left, the window's actions on the right. `snapshot` draws it without scrolling or
/// motion, for the image the opening and closing animations warp.
package struct ResultTabBar: View {
    package let state: ResultTabsState
    package let actions: ResultTabActions
    package var snapshot = false
    @State private var imageCopy = ImageCopy.idle

    package init(state: ResultTabsState, actions: ResultTabActions, snapshot: Bool = false) {
        self.state = state
        self.actions = actions
        self.snapshot = snapshot
    }

    /// The shown page, when its task revision can be rated.
    private var rated: TaskResultID? {
        guard let id = state.tabs.active, id.revision != nil else { return nil }
        return id
    }

    /// A page still being written is copied once it is complete.
    private var canCopyImage: Bool {
        guard let session = state.session(state.tabs.active) else { return false }
        return session.loader != nil && !session.loading
    }

    private func copyImage() {
        guard imageCopy != .working else { return }
        imageCopy = .working
        Task {
            let copied = await actions.copyImage()
            imageCopy = copied ? .copied : .failed
            CopyFeedback.announce(imageCopy.help)
        }
    }

    package var body: some View {
        HStack(spacing: 2) {
            GeometryReader { geometry in strip(available: geometry.size.width) }
            HStack(spacing: 2) {
                if let id = rated {
                    let shown = state.feedback[id]
                    let rate = { (choice: TaskFeedbackChoice) in actions.rate(id, choice) }
                    ResultBarButton(help: TaskFeedbackText.useful) {
                        rate(TaskFeedbackChoice(rating: .useful))
                    } label: {
                        Image(
                            systemName: shown?.rating == .useful
                                ? "hand.thumbsup.fill" : "hand.thumbsup"
                        )
                        .font(.system(size: 13, weight: .medium))
                    }
                    Menu {
                        TaskFeedbackReasons(send: rate)
                    } label: {
                        Image(
                            systemName: shown?.rating == .notUseful
                                ? "hand.thumbsdown.fill" : "hand.thumbsdown"
                        )
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white.opacity(0.62))
                        .frame(width: 28, height: 28)
                        .contentShape(Rectangle())
                    }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                    .help(shown.map(TaskFeedbackText.choice) ?? TaskFeedbackText.notUseful)
                    .accessibilityLabel(TaskFeedbackText.notUseful)
                }
                ResultBarButton(help: imageCopy.help, action: copyImage) {
                    switch imageCopy {
                    case .working: ProgressView().controlSize(.small).scaleEffect(0.7)
                    default:
                        Image(systemName: imageCopy.symbol)
                            .font(.system(size: 13, weight: .medium))
                    }
                }
                .disabled(!canCopyImage)
                .task(id: imageCopy) {
                    // Like every copy entry, the result reads for two seconds.
                    guard imageCopy == .copied || imageCopy == .failed else { return }
                    try? await Task.sleep(for: .seconds(2))
                    if !Task.isCancelled { imageCopy = .idle }
                }
                Rectangle().fill(.white.opacity(0.12)).frame(width: 1, height: 16)
                    .padding(.horizontal, 4)
                ResultBarButton(
                    help: L10n.text("关闭全部结果（Esc）", "Close all results (Esc)"),
                    accessibilityLabel: L10n.text("关闭全部结果", "Close all results"),
                    action: actions.closeAll
                ) {
                    Image(systemName: "xmark").font(.system(size: 13, weight: .medium))
                }
            }
            .fixedSize()
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: ResultTabMetrics.barHeight)
        .background {
            Color(red: 17 / 255, green: 19 / 255, blue: 22 / 255)
            // The bar's empty space moves the window; tabs and buttons sit above it.
            if !snapshot { WindowDragRegion() }
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(.white.opacity(0.08)).frame(height: 1)
        }
    }

    @ViewBuilder
    private func strip(available: CGFloat) -> some View {
        let sessions = state.tabs.order.compactMap { state.session($0) }
        let widths = sessions.map { tabWidth(for: $0, available: available) }
        let total = ResultTabMetrics.stripWidth(tabWidths: widths)
        let row = HStack(spacing: ResultTabMetrics.tabSpacing) {
            ForEach(sessions, id: \.id) { session in
                ResultTab(
                    session: session, selected: session.id == state.tabs.active,
                    unseen: state.unseen.contains(session.id), snapshot: snapshot,
                    select: { actions.select(session.id) }, close: { actions.close(session.id) }
                )
                .frame(width: tabWidth(for: session, available: available))
                .id(session.id)
            }
        }
        Group {
            if total > available && !snapshot {
                ScrollViewReader { reader in
                    ScrollView(.horizontal, showsIndicators: false) {
                        row.background {
                            ResultTabScrollObserver { state.tabScrollOffset = $0 }
                        }
                    }
                    .onChange(of: state.tabs.active, initial: true) { _, active in
                        if let active { reader.scrollTo(active, anchor: .trailing) }
                    }
                }
            } else if snapshot {
                row.offset(x: -max(0, min(state.tabScrollOffset, total - available)))
            } else {
                row.onAppear { state.tabScrollOffset = 0 }
            }
        }
        .frame(
            width: min(total, available), height: ResultTabMetrics.barHeight, alignment: .leading
        )
        .clipped()
    }

    private func tabWidth(for session: ResultPageSession, available: CGFloat) -> CGFloat {
        // Use the same weight in every state so selecting or hovering never moves the close target.
        let titleWidth = (session.task.title as NSString).size(withAttributes: [
            .font: NSFont.systemFont(ofSize: ResultTabMetrics.titleFontSize, weight: .medium)
        ]).width
        return ResultTabMetrics.tabWidth(
            titleWidth: titleWidth, availableWidth: available)
    }
}

private struct ResultTab: View {
    let session: ResultPageSession
    let selected: Bool
    let unseen: Bool
    let snapshot: Bool
    let select: () -> Void
    let close: () -> Void
    @State private var hovering = false
    @State private var closeHovering = false

    var body: some View {
        HStack(spacing: ResultTabMetrics.titleCloseSpacing) {
            Button(action: select) {
                HStack(spacing: ResultTabMetrics.indicatorSpacing) {
                    Group {
                        if session.loading {
                            LoadingDot(animated: !snapshot)
                                .frame(
                                    width: ResultTabMetrics.indicatorSize,
                                    height: ResultTabMetrics.indicatorSize)
                        } else if unseen {
                            Circle()
                                .fill(Color(red: 133 / 255, green: 183 / 255, blue: 235 / 255))
                                .frame(
                                    width: ResultTabMetrics.indicatorSize,
                                    height: ResultTabMetrics.indicatorSize
                                )
                                .accessibilityLabel(L10n.text("新结果", "New result"))
                        } else {
                            Image(systemName: "doc.richtext")
                                .font(.system(size: ResultTabMetrics.iconSize, weight: .medium))
                                .accessibilityHidden(true)
                        }
                    }
                    .frame(
                        width: ResultTabMetrics.iconSize,
                        height: ResultTabMetrics.iconSize)
                    Text(session.task.title)
                        .font(.system(size: ResultTabMetrics.titleFontSize, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .padding(.leading, ResultTabMetrics.leadingPadding)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(session.task.title)
            .accessibilityLabel(session.task.title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            Button(action: close) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .frame(width: ResultTabMetrics.closeSize, height: ResultTabMetrics.closeSize)
                    .background(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .fill(.white.opacity(closeHovering ? 0.12 : 0))
                    )
                    .contentShape(Rectangle())
                    .onHover { closeHovering = $0 }
            }
            .buttonStyle(.plain)
            .fixedSize()
            .opacity(selected || hovering ? 0.85 : 0.6)
            .help(L10n.text("关闭标签（⌘W）", "Close tab (⌘W)"))
            .accessibilityLabel(L10n.text("关闭标签", "Close tab"))
            .padding(.trailing, ResultTabMetrics.trailingPadding)
        }
        .foregroundStyle(.white.opacity(selected ? 0.95 : hovering ? 0.85 : 0.68))
        .frame(height: 28)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(.white.opacity(selected ? 0.12 : hovering ? 0.08 : 0.04))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(.white.opacity(selected ? 0.1 : 0.06), lineWidth: 1)
                .allowsHitTesting(false)
        )
        .onHover { hovering = $0 }
    }
}

/// Marks a page that is still streaming in.
private struct LoadingDot: View {
    let animated: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dimmed = false

    var body: some View {
        Circle()
            .fill(Color(red: 93 / 255, green: 202 / 255, blue: 165 / 255))
            .frame(width: ResultTabMetrics.indicatorSize, height: ResultTabMetrics.indicatorSize)
            .opacity(dimmed ? 0.25 : 1)
            .accessibilityLabel(L10n.text("正在加载", "Loading"))
            .onAppear {
                guard animated, !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) {
                    dimmed = true
                }
            }
    }
}

private struct ResultBarButton<Label: View>: View {
    let help: String
    var accessibilityLabel: String?
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.isEnabled) private var enabled
    @State private var hovering = false

    init(
        help: String, accessibilityLabel: String? = nil, action: @escaping () -> Void,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.help = help
        self.accessibilityLabel = accessibilityLabel
        self.action = action
        self.label = label
    }

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(
                    .white.opacity(!enabled ? 0.3 : hovering ? 0.95 : 0.62)
                )
                .frame(minWidth: 28, minHeight: 28)
                .padding(.horizontal, 2)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(.white.opacity(enabled && hovering ? 0.08 : 0))
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
        .accessibilityLabel(accessibilityLabel ?? help)
    }
}

/// The page-image copy button's states: copying a long page takes a moment.
private enum ImageCopy: Equatable {
    case idle, working, copied, failed

    var symbol: String {
        switch self {
        case .idle, .working: "doc.on.doc"
        case .copied: "checkmark"
        case .failed: "exclamationmark.triangle"
        }
    }

    var help: String {
        switch self {
        case .idle: L10n.text("复制结果页图片", "Copy the result page as an image")
        case .working: L10n.text("正在生成图片…", "Making the image…")
        case .copied: L10n.text("已复制图片", "Image copied")
        case .failed: L10n.text("图片生成失败", "Couldn't make the image")
        }
    }
}

private struct WindowDragRegion: NSViewRepresentable {
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
    final class DragView: NSView {
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }
}
