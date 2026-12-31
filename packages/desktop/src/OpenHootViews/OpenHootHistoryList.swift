import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// 语音记录: what was said by day on the left, spoken tasks and dictations together, and the chosen
/// record in full on the right.
struct OpenHootHistoryView: View {
    let entries: [OpenHootHistory.Entry]
    @Bindable var state: MainWindowState
    let side: CGFloat
    let narrow: Bool
    let capturing: Bool
    let recordActions: RecordActions
    let tasks: [TaskSnapshot]
    let dictionary: ProofreadingDictionary
    let recordings: DictationRecordings?
    let openTask: (String) -> Void
    @State private var player = RecordingPlayer()

    /// The record last chosen while it is there, otherwise the newest.
    static func shown(_ id: String?, in entries: [OpenHootHistory.Entry]) -> OpenHootHistory.Entry? {
        entries.first { $0.id == id } ?? entries.first
    }

    var body: some View {
        let filter = state.historyFilter
        let entries = filter.entries(in: self.entries)
        if let entry = Self.shown(state.historyFocus, in: entries) {
            let recording = entry.input?.recorded == true ? recordings?.url(id: entry.id) : nil
            let task = entry.taskIDs.count == 1 ? tasks.first { $0.id == entry.id } : nil
            MainSplit(side: side) {
                MainDayList(
                    items: entries, selection: entry.id, at: \.at, title: \.said,
                    accessibility: L10n.text("语音记录", "History"), open: { state.historyFocus = $0 },
                    play: recording.flatMap { url in capturing ? nil : { player.toggle(url) } },
                    delete: OpenHootHistoryDetail.deletion(entry, task: task, actions: recordActions),
                    highlight: filter.words, counts: true
                ) { entry in
                    Text(entry.input?.app.map { InstalledApp.known($0).name } ?? Self.kind(entry))
                        + Text(L10n.text("，", ", ")) + recordTime(entry.at)
                }
                // A new choice starts at the top.
                .id(filter)
            } detail: {
                OpenHootHistoryDetail(
                    entry: entry, side: side, narrow: narrow, capturing: capturing, recordActions: recordActions,
                    task: task, dictionary: dictionary, player: player, recording: recording, openTask: openTask,
                    highlight: filter.words
                )
                .id(entry.id)
            }
            .onChange(of: entry.id) { player.stop() }
            .onChange(of: capturing) { player.stop() }
            .onChange(of: state.visible) { if !state.visible { player.stop() } }
            .onDisappear { player.stop() }
        } else {
            nothing(filter.words)
        }
    }

    private func nothing(_ words: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            MainPageRule().padding(.bottom, MainTheme.sectionGap)
            Text(
                words.isEmpty
                    ? L10n.text("没有符合的记录", "Nothing to show")
                    : L10n.text("没有找到“\(words)”", "Nothing matches “\(words)”")
            )
            .font(.system(size: 22, weight: .semibold)).tracking(-0.5).lineLimit(2)
            .accessibilityAddTraits(.isHeader)
            Button(L10n.text("查看全部记录", "Show all history")) { state.historyFilter = HistoryFilter() }
                .buttonStyle(.plain).font(.system(size: 14, weight: .medium)).foregroundStyle(MainTheme.accent)
                .padding(.top, MainTheme.controlGap)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, side)
    }

    static func kind(_ entry: OpenHootHistory.Entry) -> String {
        entry.kind == .task ? ShortcutPurpose.openHootTask.title : ShortcutPurpose.openHootInput.title
    }
}
