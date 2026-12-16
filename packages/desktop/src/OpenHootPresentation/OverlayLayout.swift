import AppKit
import Observation
import OpenHootContracts
import OpenHootInterface

/// Derives the visible rows, size and hit regions from presentation state.
extension ActivityOverlayModel {

    // MARK: Derived state

    package var problem: String? { localProblem ?? core.problemText?.text }
    /// How to start capturing from any app, or where to fix the shortcut when it cannot be used.
    package var startHint: String {
        guard let captureShortcut else {
            return L10n.text("快捷键不可用，请在设置中更换", "Shortcut unavailable. Change it in Settings")
        }
        return L10n.text(
            "\(captureShortcut.text)，唤起语音助手", "\(captureShortcut.text) for Voice Assistant")
    }
    package var weak: Bool { capturing && core.network == .weak }
    package var listening: Bool {
        capturing && core.voiceSession == nil && core.isCapturing && core.wakeID != nil && localProblem == nil
    }
    /// Listening shows in the capsule at the bottom of the screen, never on the island
    /// (owner 2026-12-02): the island keeps its height while the person speaks.
    package var rowHeight: CGFloat { geometry.rowHeight }
    /// Only a physical notch needs its own row above a message or card.
    package var headerHeight: CGFloat { geometry.hasNotch ? rowHeight : 0 }
    /// The tasks page: those still on the island and those the core archived. A task is archived before it
    /// leaves the island, so the live copy wins until `tasks.cleared` arrives.
    package var allTasks: [TaskSnapshot] {
        let live = Set(tasks.map(\.id))
        return tasks + archivedTasks.filter { !live.contains($0.id) }
    }
    /// How long a result opened by itself stays open when nobody points at it: eight seconds, a
    /// twentieth of a second more for every character of its summary beyond forty, at most fifteen.
    package static func resultDetailDuration(_ task: TaskSnapshot) -> Double {
        min(15, 8 + Double(max(0, (task.summary ?? task.title).count - 40)) * 0.05)
    }
    /// How long a task that ended (done, failed or cancelled) stays on the ring (owner 2026-12-01).
    package static let ringRetention: TimeInterval = 15
    /// How many tasks the open island lists (owner 2026-12-01).
    package static let historyLimit = 10

    /// A live conversation owns the island from the first capture, including before its
    /// first complete instruction. History stays available through allTasks in the main window.
    package var voiceDetail: TaskSnapshot? {
        guard let task = detailTask, task.isVoiceConversation || task.id == core.voiceSession?.taskID else {
            return nil
        }
        return task
    }

    /// For other tasks the open island lists, oldest first, the newest `historyLimit` of those on the
    /// island and those the core archived, with every task not yet ended (running, asking, held,
    /// waiting) among them. Hovering opens them at any time, capturing or not (owner 2026-12-01).
    package var islandTasks: [TaskSnapshot] {
        if let voice = core.voiceSession {
            guard let id = voice.taskID else { return [] }
            return tasks.first(where: { $0.id == id }).map { [$0] } ?? []
        }
        let ordered = allTasks.sorted { ($0.startedAt, $0.seq) < ($1.startedAt, $1.seq) }
        if let latest = ordered.last, latest.isVoiceConversation,
            !ordered.contains(where: { !Self.ended($0) && $0.id != latest.id })
        {
            return [latest]
        }
        let all = ordered.filter { !$0.isVoiceConversation || !Self.ended($0) }
        let open = all.filter { !Self.ended($0) }
        let room = max(0, Self.historyLimit - open.count)
        let kept = Set(open.map(\.id) + all.filter(Self.ended).suffix(room).map(\.id))
        return all.filter { kept.contains($0.id) }
    }

    /// The ring beside the notch shows what needs attention now: tasks running or asking the person,
    /// a result still being prepared, and for `ringRetention` a task that ended. A parked (`waiting`)
    /// task is only listed when the island opens (owner 2026-12-01).
    package var ringTasks: [TaskSnapshot] {
        islandTasks.filter { task in
            switch task.status {
            case .running, .asking, .proposed: return true
            case .waiting: return false
            case .done, .failed, .cancelled:
                if task.resultMode == .pending || resultPhases[task.id] == .running { return true }
                return ringClock.timeIntervalSince1970 - Self.endedAt(task) < Self.ringRetention
            }
        }
    }

    private static func ended(_ task: TaskSnapshot) -> Bool {
        task.status == .done || task.status == .failed || task.status == .cancelled
    }

    /// When a task ended, in seconds since 1970.
    static func endedAt(_ task: TaskSnapshot) -> TimeInterval {
        (task.finishedAt ?? task.startedAt) / 1000
    }

    /// Wakes the ring when the next ended task on it is due to leave.
    func scheduleRingRefresh() {
        ringTimer?.cancel()
        ringTimer = nil
        let now = Date()
        if ringClock < now { ringClock = now }
        let due = islandTasks.filter(Self.ended).map { Self.endedAt($0) + Self.ringRetention }
            .filter { $0 > now.timeIntervalSince1970 }.min()
        guard let due else { return }
        ringTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(due - Date().timeIntervalSince1970))
            guard !Task.isCancelled, let self else { return }
            self.ringTimer = nil
            self.scheduleRingRefresh()
        }
    }
    /// A task ring or presence icon is visible when the island is closed.
    package var busy: Bool { !ringTasks.isEmpty || presence != nil }
    package var showsDetail: Bool { detailOpen && !islandTasks.isEmpty }
    private var toastVisible: Bool { toast?.row != nil }
    private var hasHoverContent: Bool {
        connectorReviewFolded || problem != nil || !islandTasks.isEmpty
    }
    package var open: Bool {
        confirmingConnectorAction || showsDetail || toastVisible || menuOpen || hint != nil
            || launch != nil || (pointerInside && (geometry.hasNotch || hasHoverContent))
    }
    package var showsIsland: Bool { geometry.hasNotch || open || busy || showsGlance }
    package var showsRows: Bool { open && !showsDetail }
    /// Closed, the island keeps one short line under the notch while a wake listens or a task is in
    /// progress; anything that opens the island tells more and takes its place.
    package var showsGlance: Bool {
        (glance != nil || presenceLine != nil) && !open
    }
    /// A click on the open island shows the detail sheet, also while a toast has the rows.
    var opensDetail: Bool { pointerInside && !showsDetail && !islandTasks.isEmpty }
    var runsProblemAction: Bool {
        pointerInside && !showsDetail && problemAction != nil && localProblem != nil
    }
    var runsToastAction: Bool { pointerInside && !showsDetail && toastAction != nil }
    /// The island stands in for the main window during a launch, so a click on it opens the window.
    package var opensMainWindow: Bool { pointerInside && !showsDetail && launch != nil }
    package var clickable: Bool {
        runsToastAction || runsProblemAction || opensMainWindow || opensDetail
    }

    /// What the sheet shows, as far as its height goes: the task at its stage. Its tab row is always
    /// there, whatever the number of tasks.
    package var sheetContent: String? {
        guard let task = detailTask else { return nil }
        return [
            task.id, task.status.rawValue, task.revision.map(String.init) ?? "-",
            task.resultMode?.rawValue ?? "-",
        ].joined(separator: "|")
    }

    package func sheetMeasured(_ height: CGFloat, for content: String?) {
        sheetMeasuredFor = content
        sheetHeight = height
    }

    /// The sheet's height once it has measured what it shows now. Until then the island opens as
    /// tall as the sheet can be: the last task's height could cut off this one's result and its
    /// buttons, as a long result opened right after a short one did (2026-12-04).
    private var detailHeight: CGFloat {
        sheetMeasuredFor == sheetContent
            ? min(sheetHeight, NotchGeometry.sheet) : NotchGeometry.sheet
    }

    package var layout: ActivityOverlayLayout {
        let detail = confirmingConnectorAction || showsDetail
        let lines = CGFloat(rows.count)
        let glanced = showsGlance
        let extra =
            detail
            ? (connectorReviewHeight ?? detailHeight)
            : open
                ? NotchGeometry.firstLine + (lines - 1) * NotchGeometry.nextLine
                : glanced ? NotchGeometry.glanceLine : 0
        let openRadius: CGFloat = detail ? 24 : lines > 1 ? 20 : 18
        // Listening does not widen it: speaking shows in the capsule at the bottom (owner 2026-12-02).
        let width: CGFloat
        if detail {
            width = geometry.detailWidth
        } else if open {
            width = geometry.hoverWidth
        } else if !geometry.hasNotch && busy && !glanced {
            width = presence != nil && !ringTasks.isEmpty ? 76 : 48
        } else {
            width = busy ? geometry.compactWidth : geometry.notchWidth
        }
        if geometry.hasNotch {
            return ActivityOverlayLayout(
                width: width, height: rowHeight + extra,
                bottomRadius: open ? openRadius : glanced ? 12 : 10,
                topRadius: 0,
                // Idle, the island is exactly the hardware notch: no shoulders reach into the menu bar.
                // The glance line hangs below the menu bar, over the window underneath.
                shoulder: busy || open ? NotchGeometry.shoulder : 0,
                shadow: open ? 0.45 : glanced ? 0.3 : 0)
        }
        return ActivityOverlayLayout(
            width: width, height: open ? extra : rowHeight, bottomRadius: open ? openRadius : 16,
            topRadius: open ? openRadius : 16, shoulder: 0, shadow: 0.28)
    }

    /// Whether a point in screen coordinates is on the island, for pointer tracking.
    package func contains(_ point: CGPoint) -> Bool {
        guard showsIsland else { return false }
        let layout = layout
        // The glance line hangs over the window below for as long as a task runs, and is only read in
        // passing: the pointer and its clicks pass through it to that window. The row level with the
        // notch still opens the island.
        let height = showsGlance ? rowHeight : layout.height
        let body = CGRect(
            x: geometry.centerX - layout.width / 2,
            y: geometry.topY - geometry.topInset - height,
            width: layout.width,
            height: height + geometry.topInset + 2)
        return body.contains(point)
    }

    /// At rest the external display has no clickable panel. Its top edge still gives access to
    /// history, parked tasks and a folded confirmation when the pointer reaches the centre.
    package func canRevealAtTopEdge(_ point: CGPoint) -> Bool {
        return point.y <= geometry.topY && point.y >= geometry.topY - 2
            && abs(point.x - geometry.centerX) < geometry.notchWidth / 2
            && !showsIsland && hasHoverContent
    }

    /// Where the overview's task line is on screen, while it is on show: the last line, when it tells of
    /// a task rather than a sentence, a hint or a problem.
    package var taskLineFrame: CGRect? {
        guard showsRows, !islandTasks.isEmpty, let line = rows.indices.last else { return nil }
        switch rows[line] {
        case .finished, .running: break
        case .transcript, .quiet, .hint, .notice, .problem, .launch: return nil
        }
        let above =
            line == 0 ? 0 : NotchGeometry.firstLine + CGFloat(line - 1) * NotchGeometry.nextLine
        let height = line == 0 ? NotchGeometry.firstLine : NotchGeometry.nextLine
        let top = geometry.topY - geometry.topInset - headerHeight - above
        let width = geometry.hoverWidth
        return CGRect(
            x: geometry.centerX - width / 2, y: top - height, width: width, height: height)
    }

    /// The task the overview talks about: the newest one still running, else the newest one asking
    /// the person, else the newest one.
    package var overviewTask: TaskSnapshot? {
        let listed = islandTasks
        return listed.last { $0.status == .running } ?? listed.last { $0.status == .asking }
            ?? listed.last
    }

    package var detailTask: TaskSnapshot? {
        islandTasks.first { $0.id == detailTaskID } ?? overviewTask
    }

    /// A toast, a hint, a problem or the launch has the island to itself; otherwise the overview is
    /// the latest sentence while capturing and the latest task while there is one.
    package var rows: [RowContent] {
        if let row = toast?.row { return [row] }
        if let hint { return [.hint(hint)] }
        if let problem {
            return [.problem(problem, action: localProblem == nil ? nil : problemAction?.label)]
        }
        switch launch {
        case .connecting?:
            return [.launch(L10n.text("正在连接 OpenHoot…", "Connecting to OpenHoot…"), ready: false)]
        case .ready?: return [.launch(startHint, ready: true)]
        case nil: break
        }
        // What is being said shows nowhere on the island: speaking belongs to the capsule at the
        // bottom of the screen (owner 2026-12-02).
        var rows: [RowContent] = []
        if let task = overviewTask {
            if task.status == .running, task.id == core.voiceSession?.taskID {
                rows.append(
                    .running(title: voiceProgress(task) ?? L10n.text("进行中", "Working"), startedAt: task.startedAt))
            } else if task.resultMode == .pending || resultPhases[task.id] == .running {
                rows.append(
                    .running(title: task.progressLine() ?? task.title, startedAt: task.startedAt))
            } else {
                rows.append(Self.overviewRow(task))
            }
        }
        return rows.isEmpty ? [.quiet(startHint)] : rows
    }

    package var showsChevron: Bool {
        toast?.row == nil && hint == nil && problem == nil && launch == nil && !islandTasks.isEmpty
    }
}
