import OpenHootContracts
import OpenHootDesktop
import OpenHootInterface
import OpenHootPresentation
import SwiftUI

/// Home below the capture stage: what still needs setting up, then the words dictated, a chart of
/// the days and the latest things said.
struct HomeOverview: View {
    let hotkey: HotkeyMonitor
    let model: ActivityOverlayModel
    let records: DictationStores

    /// The speech model, the permissions and the optional AI subscription; nil until the permissions were
    /// read once, so nothing shows as missing for a moment at launch.
    let setup: HomeSetup?
    let state: MainWindowState
    let act: (HomeSetup.Action) -> Void

    static func needsPerson(_ setup: HomeSetup) -> Bool { !setup.complete && !setup.onlyChecking }

    static func showsCard(_ setup: HomeSetup, state: MainWindowState) -> Bool {
        needsPerson(setup) || state.setupCompletionPending
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let setup, Self.showsCard(setup, state: state) {
                HomeSetupCard(
                    setup: setup, gesture: hotkey.openHootTaskGesture.text, act: act,
                    dismiss: state.dismissSetupCompletion
                )
                .padding(.top, 6)
            }
            ForEach(ShortcutPurpose.allCases, id: \.self) { use in
                if HomeShortcutProblem.shows(hotkey, for: use) { HomeShortcutProblem(hotkey: hotkey, use: use) }
            }
            HomeFigures(
                hotkey: hotkey, model: model, records: records, state: state,
                waits: setup.map { Self.needsPerson($0) && $0.inputUnset } == true)
        }
        .onChange(of: setup.map(Self.needsPerson) == true, initial: true) { _, needs in
            if needs { state.noteSetupRequirement() }
        }
    }
}

/// Holds only what it observes, so the words of a capture under way do not count everything again.
private struct HomeFigures: View {
    let hotkey: HotkeyMonitor
    let model: ActivityOverlayModel
    let records: DictationStores
    let state: MainWindowState
    let waits: Bool

    var body: some View {
        // The days move on at midnight, also while the window stays open.
        TimelineView(.everyMinute) { context in
            HomeNumbers(
                hotkey: hotkey, model: model, records: records, state: state, waits: waits, now: context.date)
        }
    }
}

struct HomeNumbers: View {
    let hotkey: HotkeyMonitor
    let model: ActivityOverlayModel
    let records: DictationStores
    let state: MainWindowState
    /// Dictation cannot start before the card above is done.
    var waits = false
    let now: Date

    var body: some View {
        let spoken = OpenHootHistory.entries(model.allTasks)
        let summary = HomeSummary(usage: records.usage, spoken: spoken, days: state.usageDays, now: now)
        let rows = HomeRecentRow.latest(spoken: spoken, inputs: records.history.items, now: now)
        let shortcut = HomeShortcut(hotkey)
        let unused = records.tally.words == 0 && records.usage.firstDay == nil && rows.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: 24) {
                TightText(
                    unused ? shortcut?.headline ?? summary.headline : summary.headline, size: 92, tracking: -4,
                    tabular: false
                )
                .lineLimit(1).minimumScaleFactor(0.4).fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).frame(height: 100)
                .accessibilityAddTraits(.isHeader)
                .help(lifetime(tasks: spoken.count))
                beside(summary, lifetime: lifetime(tasks: spoken.count))
            }
            .padding(.top, 16)
            HomeChart(points: records.usage.days(30, now: now), range: state.usageDays, now: now)
                .padding(.top, 26)
            HomeRecent(rows: rows, hint: hint(shortcut), open: state.revealRecord)
                .padding(.top, 24)
        }
    }

    private func hint(_ shortcut: HomeShortcut?) -> String {
        (waits ? L10n.text("先在上面完成设置。", "Finish setting up above first. ") : "")
            + (shortcut?.firstUse ?? HomeSetup.dictationHint)
    }

    private func lifetime(tasks: Int) -> String {
        HomeSummary.lifetime(words: records.tally.words, tasks: tasks, savedMinutes: records.tally.savedMinutes)
    }

    /// The range and what the days in it come to. The height stays, so the tabs do not move with
    /// the number of lines.
    private func beside(_ summary: HomeSummary, lifetime: String) -> some View {
        VStack(alignment: .trailing, spacing: 8) {
            WordTabs(
                L10n.text("时间范围", "Range"),
                options: MainWindowState.usageDays.map { ($0, L10n.text("\($0) 天", "\($0) days")) },
                selection: state.usageDays
            ) { state.usageDays = $0 }
            .help(lifetime)
            VStack(alignment: .trailing, spacing: 0) {
                ForEach(summary.lines, id: \.self) { Text($0).frame(height: 20) }
            }
            .font(.system(size: 14)).monospacedDigit().foregroundStyle(MainTheme.muted)
            .help(HomeSummary.savedNote)
        }
        .fixedSize().frame(minHeight: 96, alignment: .top)
    }
}

/// What Home says about the last days: the words in large type and up to three lines beside them.
struct HomeSummary: Equatable {
    let headline: String
    let lines: [String]

    @MainActor init(
        usage: DictationUsage, spoken: [OpenHootHistory.Entry], days: Int, now: Date,
        calendar: Calendar = DictationUsage.calendar
    ) {
        let total = usage.total(days, now: now)
        let start = usage.days(days, now: now).first?.date ?? now
        let tasks = spoken.count { $0.at >= start.timeIntervalSince1970 * 1000 }
        headline = PageText.words(total.words)
        let anything = usage.firstDay != nil || !spoken.isEmpty
        lines = [
            Self.counted(dictations: total.dictations, tasks: tasks, ever: anything),
            Self.saved(
                total.savedMinutes, since: usage.partlyKept(days, now: now), now: now, calendar: calendar),
            usage.change(days, now: now).map { Self.change($0, days: days) },
        ].compactMap(\.self)
    }

    static func counted(dictations: Int, tasks: Int, ever: Bool = true) -> String {
        let asked = L10n.text(
            "\(PageText.number(tasks)) 个任务", tasks == 1 ? "1 task" : "\(PageText.number(tasks)) tasks")
        let spoken = PageText.dictations(dictations)
        switch (dictations > 0, tasks > 0) {
        case (true, true): return L10n.text("共 \(spoken)、\(asked)", "in \(spoken) and \(asked)")
        case (true, false): return L10n.text("共 \(spoken)", "in \(spoken)")
        case (false, true): return asked
        case (false, false):
            return ever
                ? L10n.text("没有语音输入", "Nothing dictated") : L10n.text("还没有语音输入", "Nothing dictated yet")
        }
    }

    /// Whole hours from the first one on: it is an estimate. `since` is the day speaking time began to
    /// be kept, when that is later than the first of these days.
    static func saved(_ minutes: Int?, since: Date?, now: Date, calendar: Calendar) -> String? {
        guard let minutes, minutes > 0 else { return nil }
        let time = duration(minutes)
        guard let since else { return L10n.text("比打字省了约 \(time)", "about \(time) saved over typing") }
        let day = PageText.day(since, now: now, calendar: calendar)
        return L10n.text("\(day)以来比打字省了约 \(time)", "about \(time) saved over typing since \(day)")
    }

    private static func duration(_ minutes: Int) -> String {
        let hours = Int((Double(minutes) / 60).rounded())
        return minutes < 60
            ? L10n.text("\(minutes) 分钟", "\(minutes) min") : L10n.text("\(hours) 小时", "\(hours) hr")
    }

    static func change(_ percent: Int, days: Int) -> String {
        let change = percent > 0 ? "+\(percent)%" : "\(percent)%"
        return L10n.text("比前 \(days) 天 \(change)", "\(change) vs previous \(days) days")
    }

    /// Everything since OpenHoot was installed, for the numbers of the last days.
    static func lifetime(words: Int, tasks: Int, savedMinutes: Int) -> String {
        let count = PageText.number(tasks)
        let asked = L10n.text("\(count) 个任务", tasks == 1 ? "1 task" : "\(count) tasks")
        let saved = duration(savedMinutes)
        let parts = [
            PageText.words(words), tasks > 0 ? asked : nil,
            savedMinutes > 0 ? L10n.text("比打字省了约 \(saved)", "about \(saved) saved over typing") : nil,
        ]
        .compactMap(\.self)
        return L10n.text(
            "只数已经完成的语音输入。装上 OpenHoot 以来一共 \(parts.joined(separator: "，"))。",
            "Counts finished dictations. Since you installed OpenHoot: \(parts.joined(separator: ", ")).")
    }

    static var savedNote: String {
        let (words, characters) = (Int(DictationUsage.typedWords), Int(DictationUsage.typedCharacters))
        return L10n.text(
            "按每分钟打 \(characters) 个汉字或 \(words) 个英文单词估算，已减去说话的时间。",
            "Compared with typing \(words) words or \(characters) Chinese characters a minute, less the time you spent speaking."
        )
    }
}

/// The dictation shortcut in Home's sentences. Nil while it cannot be used.
struct HomeShortcut {
    private let key: String
    private let tap: (chinese: String, english: String)
    private let double: Bool

    @MainActor init?(_ hotkey: HotkeyMonitor) {
        guard hotkey.problem(for: .openHootInput) == nil else { return nil }
        let shortcut = hotkey.shortcuts[.openHootInput]
        key = Self.short(hotkey.title(for: .openHootInput).text)
        double = shortcut.isDoubleTap
        if case .modifierTap = shortcut.physical {
            tap = ("短按", "tap")
        } else {
            tap = ("按一下", "press")
        }
    }

    /// `Right ⌥`: a modifier's symbol says enough in a sentence.
    static func short(_ title: String) -> String {
        let words = title.split(separator: " ")
        guard words.count > 1, let last = words.last, ["Control", "Option", "Shift", "Command"].contains(last)
        else { return title }
        return words.dropLast().joined(separator: " ")
    }

    /// Chinese sets a key that does not begin or end in Chinese apart from the words beside it.
    private var before: String { key.unicodeScalars.first?.properties.isIdeographic == true ? "" : " " }
    private var after: String { key.unicodeScalars.last?.properties.isIdeographic == true ? "" : " " }

    var headline: String {
        double
            ? L10n.text("双击\(before)\(key)", "Double-tap \(key)") : L10n.text("按\(before)\(key)", "Press \(key)")
    }

    var anywhere: String {
        double
            ? L10n.text("在任意 App 里语音输入，双击\(before)\(key)。", "To dictate in any app, double-tap \(key).")
            : L10n.text(
                "在任意 App 里语音输入，\(tap.chinese)或按住\(before)\(key)。",
                "To dictate in any app, \(tap.english) or hold \(key).")
    }

    var firstUse: String {
        let start = double ? ("双击", "double-tap") : tap
        return L10n.text(
            "把光标放在能打字的地方，\(start.0)\(before)\(key)\(after)开始说话，再按一下结束。",
            "Put the cursor anywhere you can type, then \(start.1) \(key) to start and \(tap.english) it again to finish."
        )
    }
}

/// A shortcut that cannot be used, with the ways to put it right. Settings changes shortcuts that work.
private struct HomeShortcutProblem: View {
    let hotkey: HotkeyMonitor
    let use: ShortcutPurpose

    static func shows(_ hotkey: HotkeyMonitor, for use: ShortcutPurpose) -> Bool {
        hotkey.recordingPurpose == use || hotkey.notice(for: use) != nil || hotkey.problem(for: use) != nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.text("\(use.title)快捷键", "\(use.title) shortcut"))
                        .font(.system(size: 14, weight: .semibold))
                    Text(CaptureShortcutText.description(hotkey, for: use)).font(.system(size: 13)).lineSpacing(3)
                        .foregroundStyle(
                            CaptureShortcutText.warns(hotkey, for: use) ? MainTheme.danger : MainTheme.muted
                        )
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                CaptureShortcutButton(hotkey: hotkey, use: use).fixedSize()
            }
            .padding(.vertical, 12)
            Hairline()
        }
        .accessibilityElement(children: .contain)
    }
}
