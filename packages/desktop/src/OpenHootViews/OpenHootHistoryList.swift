import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// 语音记录: what was said by day on the left, spoken tasks and dictations together, and the chosen
/// record in full on the right. Every record copies its words; one that became a task also opens it
/// on the tasks page.
struct OpenHootHistoryView: View {
    let entries: [OpenHootHistory.Entry]
    @Bindable var state: MainWindowState
    let side: CGFloat
    let narrow: Bool
    let openTask: (String) -> Void

    /// The record last chosen while it is there, otherwise the newest.
    static func shown(_ id: String?, in entries: [OpenHootHistory.Entry]) -> OpenHootHistory.Entry? {
        entries.first { $0.id == id } ?? entries.first
    }

    var body: some View {
        if let entry = Self.shown(state.historyFocus, in: entries) {
            MainSplit(side: side) {
                MainDayList(
                    items: entries, selection: entry.id, at: \.at, title: \.said,
                    accessibility: L10n.text("语音记录", "History"), open: { state.historyFocus = $0 }
                ) { entry in
                    Text(Self.kind(entry)) + Text(L10n.text("，", ", ")) + recordTime(entry.at)
                }
            } detail: {
                OpenHootHistoryDetail(entry: entry, side: side, narrow: narrow, openTask: openTask)
                    .id(entry.id)
            }
        }
    }

    static func kind(_ entry: OpenHootHistory.Entry) -> String {
        entry.kind == .task ? ShortcutPurpose.openHootTask.title : ShortcutPurpose.openHootInput.title
    }
}

private struct OpenHootHistoryDetail: View {
    let entry: OpenHootHistory.Entry
    let side: CGFloat
    let narrow: Bool
    let openTask: (String) -> Void

    /// A sentence or two reads large; a long dictation reads as a page.
    private var size: CGFloat { entry.said.count > 280 ? 18 : narrow ? 24 : 30 }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(OpenHootHistoryView.kind(entry))
                Spacer(minLength: 12)
                TaskStartTime(startedAt: entry.at)
            }
            .font(.system(size: 14)).foregroundStyle(MainTheme.muted).frame(height: 44)
            .padding(.trailing, side)
            ScrollView {
                Text(entry.said).font(.system(size: size, weight: .medium))
                    .tracking(size >= 24 ? -0.6 : 0).lineSpacing(size >= 24 ? 6 : 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.top, MainTheme.controlGap).padding(.trailing, side).padding(.bottom, MainTheme.pageBottom)
                    .background { HistoryScrollBar() }
            }
            .scrollBounceBehavior(.basedOnSize)
            .overlay(alignment: .bottom) {
                // Long words fade out before the line instead of being cut by it.
                LinearGradient(
                    colors: [MainTheme.panel.opacity(0), MainTheme.panel], startPoint: .top, endPoint: .bottom
                )
                .frame(height: 32).padding(.trailing, side)
                .allowsHitTesting(false).accessibilityHidden(true)
            }
            HStack(spacing: MainTheme.rowInset) {
                CopyTextButton(text: entry.said, title: L10n.text("复制", "Copy"), primary: true)
                if entry.kind == .task {
                    Button(L10n.text("查看任务", "View task")) { openTask(entry.id) }
                        .buttonStyle(.plain).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(MainTheme.muted)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).frame(height: MainTheme.actionBarHeight)
            .overlay(alignment: .top) {
                Rectangle().fill(MainTheme.line).frame(height: 1).accessibilityHidden(true)
            }
            .padding(.trailing, side)
        }
        .padding(.leading, MainTheme.sectionGap)
    }
}
