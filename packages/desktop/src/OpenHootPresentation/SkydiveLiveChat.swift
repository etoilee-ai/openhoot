import Foundation
import Observation
import OpenHootContracts
import OpenHootInterface

/// Public Live Chat rows only. The archive never feeds the model.
@MainActor @Observable
package final class SkydiveLiveChat {
    /// Each row owns its rendering updates. A partial transcript changes one row, not the list.
    @MainActor @Observable
    package final class Entry: Identifiable {
        package enum Kind: String {
            case user, assistant, step, parallel, notice, strategy, learning, decision, reflection
        }
        package enum State: String {
            case running, completed, observed, noResult, notExecuted, dispatched, uncertain, failed, cancelled
        }
        package enum Activity: String {
            case observation, frame, action, unknown
            case waiting, ready, reassess, progress, challenge

            package var stageLabel: String? {
                switch self {
                case .waiting: L10n.text("等待条件", "Waiting")
                case .ready: L10n.text("条件满足", "Ready")
                case .reassess: L10n.text("调整方案", "Reassessing")
                case .progress: L10n.text("进展", "Progress")
                case .challenge: L10n.text("策略复核", "Strategy check")
                default: nil
                }
            }

            /// Only fixed helper milestones enter Chat. Free-form captions stay in the timeline.
            static func milestone(_ text: String) -> (activity: Self, label: String)? {
                let chinese: String
                let activity: Self
                switch text {
                case "[waiting] Check the next condition":
                    (activity, chinese) = (.waiting, "正在检查下一步的执行条件。")
                case "[ready] Condition met. Running the next action.":
                    (activity, chinese) = (.ready, "条件已满足，正在执行下一步。")
                case "[ready] Target relocated. Using the current view.":
                    (activity, chinese) = (.ready, "已在当前画面中重新定位目标。")
                case "[reassess] Input was not sent. Checking the target again.":
                    (activity, chinese) = (.reassess, "输入未发出，正在重新检查目标。")
                case "[reassess] Visual reference expired. No input sent.":
                    (activity, chinese) = (.reassess, "画面定位已失效，未发出操作。")
                case "[reassess] Invalid tool arguments. Nothing ran.":
                    (activity, chinese) = (.reassess, "工具参数无效，未执行。")
                case "[reassess] Repeated input withheld. Checking another approach.":
                    (activity, chinese) = (.reassess, "已拦下重复操作，正在评估其他方式。")
                case "[reassess] Input withheld pending new evidence.":
                    (activity, chinese) = (.reassess, "缺少新的验证信息，未发出操作。")
                case "[reassess] Same obstacle. Change the approach.":
                    (activity, chinese) = (.reassess, "再次遇到同一障碍，准备换一种方法。")
                case "[reassess] Condition unmet. Remaining actions skipped.":
                    (activity, chinese) = (.reassess, "条件未满足，已跳过剩余操作。")
                case "[progress] Conditional actions dispatched. Checking the result.":
                    (activity, chinese) = (.progress, "已发出操作，正在核对结果。")
                default: return nil
                }
                let english = text.dropFirst("[\(activity.rawValue)] ".count)
                return (activity, L10n.text(chinese, String(english)))
            }
        }

        package let id: UUID
        package let kind: Kind
        package fileprivate(set) var text: String
        @ObservationIgnored fileprivate var start = ContinuousClock.now
        @ObservationIgnored fileprivate var finish: ContinuousClock.Instant?
        @ObservationIgnored fileprivate var associated: ContinuousClock.Instant?
        package fileprivate(set) var commandID: UUID?
        package fileprivate(set) var arguments: String?
        package internal(set) var requestedScreenPoints: String?
        package fileprivate(set) var outputPreview: String?
        package fileprivate(set) var outputSummary: String?
        package fileprivate(set) var detail: String?
        package fileprivate(set) var state: State {
            didSet { if oldValue == .running && state != .running { finish = .now } }
        }
        package fileprivate(set) var activity: Activity?
        package fileprivate(set) var status: String?
        package fileprivate(set) var diagnostic: String?
        package fileprivate(set) var taskFailed = false
        package fileprivate(set) var milliseconds: Int?
        fileprivate var inputImages: Int?

        fileprivate init(_ kind: Kind, text: String, state: State, id: UUID = UUID()) {
            self.id = id
            self.kind = kind
            self.text = text
            self.state = state
        }

        func receive(_ result: SkydiveOutcome) {
            guard state != .cancelled else { return }
            let output = SkydiveToolOutput(result, tool: text)
            outputPreview = output.preview
            outputSummary = output.summary
        }
    }

    package private(set) var entries: [Entry] = []
    // Keep row identities in insertion order even when the live viewport evicts
    // completed steps while an earlier step is still running.
    @ObservationIgnored private var archive: [Entry]?

    @ObservationIgnored private var archiveStart = ContinuousClock.now
    @ObservationIgnored package var commandID: UUID?

    func startArchive() {
        archiveStart = .now
        archive = []
    }

    func discardArchive() {
        archive = nil
    }

    /// Milestones are visible live even with history disabled. Ordinary island notes are timeline-only.
    func archiveStrategy(_ label: String, activity: Entry.Activity? = nil) {
        guard activity != nil || archive != nil, let commandID else { return }
        if let previous = (archive ?? entries).last(where: { $0.kind == .strategy }),
            previous.commandID == commandID, previous.activity == activity, previous.text == label
        {
            return
        }
        let event = Entry(.strategy, text: label, state: .observed)
        if let activity {
            event.activity = activity
            append(event)
        } else {
            event.commandID = commandID
            archive?.append(event)
        }
    }

    private static func frameTitle(_ number: Int) -> String {
        L10n.text("画面 #\(number)", "Frame #\(number)")
    }

    package func archiveFrame(number: Int, frameID: String?, stamp: String, source: String) {
        guard archive != nil, let commandID else { return }
        let row = Entry(.step, text: Self.frameTitle(number), state: .observed)
        row.commandID = commandID
        row.activity = .frame
        let source = source == "live_change" ? L10n.text("实时画面变化", "Live view change") : source
        row.status = source + (frameID.map { " · " + $0 } ?? "")
        row.outputSummary = stamp + (frameID.map { "\nframe_id = " + $0 } ?? "")
        archive?.append(row)
    }

    package func visualAnswer(
        number: Int, question: String, answer: String, milliseconds: Int, failed: Bool,
        delivery: SkydiveEvent.VisualDelivery? = nil
    ) {
        guard commandID != nil else { return }
        let row = Entry(.step, text: "desktop_vision", state: failed ? .failed : .observed)
        switch delivery {
        case .progressive(let first):
            row.detail = L10n.text("首批目标 \(first) ms", "First targets in \(first) ms")
        case .background:
            row.detail = L10n.text("主动观察", "Proactive observation")
        case .contextOnly:
            row.detail = L10n.text("仅补充上下文", "Context only")
        case .superseded:
            row.state = .noResult
            row.detail = L10n.text("画面或指令已更新", "View or instruction changed")
        case nil: break
        }
        row.activity = .observation
        row.milliseconds = milliseconds
        row.finish = .now
        row.start = (row.finish ?? .now) - .milliseconds(milliseconds)
        row.status = Self.frameTitle(number)
        if let data = try? JSONSerialization.data(withJSONObject: ["reference": "#\(number)", "question": question]) {
            row.arguments = SkydiveToolArguments.preview(data)
        }
        if !answer.isEmpty, let data = try? JSONSerialization.data(withJSONObject: ["observation": answer]) {
            row.outputSummary = SkydiveToolArguments.preview(data)
        }
        append(row)
    }

    /// Public checks have their own row. They never replace the reply, count as
    /// a tool result, or include the image the observation was based on.
    package func reflection(question: String, answer: String, evidence: String, milliseconds: Int, frame: Int?) {
        let prefix = "[challenge] "
        let challenge = question.hasPrefix(prefix)
        guard commandID != nil, milliseconds >= 0,
            let question = SkydiveToolArguments.publicText(
                challenge ? String(question.dropFirst(prefix.count)) : question),
            let answer = SkydiveToolArguments.publicText(answer),
            let evidence = SkydiveToolArguments.publicText(evidence)
        else { return }
        let row = Entry(.reflection, text: question, state: .observed)
        if challenge { row.activity = .challenge }
        row.detail = answer
        row.outputSummary = evidence
        if let frame, frame > 0 { row.status = Self.frameTitle(frame) }
        let now = ContinuousClock.now
        row.start = max(archiveStart, now - .milliseconds(milliseconds))
        row.finish = now
        row.milliseconds = milliseconds
        append(row)
    }

    package func archiveLearning(_ text: String, fromModel: Bool = false) {
        guard archive != nil else { return }
        let label = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
        guard !label.isEmpty else { return }
        let findings = archive?.lazy.filter { $0.kind == .learning }
        guard (findings?.count ?? 0) < 150, findings?.contains(where: { $0.text == label }) != true else { return }
        let row = Entry(.learning, text: label, state: .observed)
        row.status = fromModel ? L10n.text("模型发现", "Model finding") : L10n.text("本地观察", "Local observation")
        row.commandID = commandID
        archive?.append(row)
    }

    package func archiveDecision(milliseconds: Int, images: Int, calls: [String], failed: Bool) {
        guard archive != nil, let commandID else { return }
        let row = Entry(.decision, text: L10n.text("模型决策", "Model decision"), state: failed ? .failed : .completed)
        row.commandID = commandID
        row.inputImages = images
        row.status = L10n.text("输入图片 \(images) 张", "\(images) new images")
        row.milliseconds = milliseconds
        row.finish = .now
        row.start = (row.finish ?? .now) - .milliseconds(milliseconds)
        row.outputSummary =
            failed
            ? L10n.text("请求失败", "Request failed")
            : calls.isEmpty ? L10n.text("返回文本", "Text response") : calls.joined(separator: "\n")
        archive?.append(row)
    }

    func finishArchive() -> [SkydiveChatRecord.Row] {
        guard archive != nil else { return [] }
        cancel()
        defer { archive = nil }
        guard archive?.contains(where: { [.user, .assistant, .step, .notice].contains($0.kind) }) == true else {
            return []
        }
        return archive?.map { $0.record(since: archiveStart) } ?? []
    }

    // The island follows this row even while later tool and response rows are appended.
    private var draft: Entry?
    private var onset: ContinuousClock.Instant?
    var hearing: Bool { onset != nil }
    var draftText: String? { draft?.text }
    @ObservationIgnored private var pendingSpeech = [Entry]()
    @ObservationIgnored private var response: Entry?

    /// Bound the live viewport during long listening sessions. Never evict a pending operation.
    private func append(_ entry: Entry) {
        if entry.kind != .user { entry.commandID = commandID }
        entries.append(entry)
        archive?.append(entry)
        if entries.count > 200, let oldest = entries.firstIndex(where: { $0.state != .running }) {
            let evicted = entries.remove(at: oldest)
            evicted.outputPreview = nil
            if archive == nil, evicted.kind == .user { pendingSpeech.removeAll { $0 === evicted } }
        }
    }

    func speechBegan() {
        if onset == nil, draft == nil { onset = .now }
    }

    package func waitingForSpeech(_ notice: String) {
        append(Entry(.notice, text: notice, state: .observed))
    }

    package func transcribing(_ text: String) {
        draft = update(draft, kind: .user, text: text, final: false)
    }

    package func recognized(_ text: String, replacingPending: Bool = false) {
        let current = draft
        draft = update(draft, kind: .user, text: text, final: true)
        guard !text.isEmpty, let row = current ?? entries.last else { return }
        if replacingPending { pendingSpeech.removeAll() }
        pendingSpeech.append(row)
    }

    /// Acknowledgements are ordered. Retire any ignored rows ahead of a match,
    /// and never reassign an earlier occurrence of the same words.
    func associateSpeech(_ text: String) -> Entry? {
        func claim(_ index: Int, count: Int = 1) -> Entry {
            let stop = index + count
            let now = ContinuousClock.now
            for row in pendingSpeech[index..<stop] {
                row.commandID = commandID
                if commandID != nil { row.associated = now }
            }
            let last = pendingSpeech[stop - 1]
            pendingSpeech.removeFirst(stop)
            return last
        }
        if let index = pendingSpeech.firstIndex(where: { $0.text == text }) { return claim(index) }
        // Continuous dictation can join several finalized utterances. A single
        // multiline transcript above takes precedence over a matching suffix.
        guard text.contains("\n") else { return nil }
        let parts = text.components(separatedBy: "\n")
        for index in pendingSpeech.indices where pendingSpeech[index].text == parts[0] {
            if pendingSpeech[index...].prefix(parts.count).map(\.text) == parts {
                return claim(index, count: parts.count)
            }
        }
        guard let index = pendingSpeech.firstIndex(where: { text.hasSuffix("\n" + $0.text) }) else { return nil }
        return claim(index)
    }

    /// A failed endpoint is display-only. Detach it from both streaming rows.
    package func speechMissed(_ notice: String) {
        onset = nil
        if let draft {
            self.draft = nil
            draft.status = L10n.text("未确认，未执行", "Unconfirmed · Not executed")
            draft.state = .noResult
        } else {
            append(Entry(.assistant, text: notice, state: .noResult))
        }
    }

    package func responding(_ text: String) {
        response = update(response, kind: .assistant, text: text, final: false)
    }

    package func reply(_ text: String) {
        response = update(response, kind: .assistant, text: text, final: true)
    }

    /// Input and output streams are cumulative. Preserve row identity when the final text arrives.
    private func update(_ current: Entry?, kind: Entry.Kind, text: String, final: Bool) -> Entry? {
        if text.isEmpty {
            if let current {
                entries.removeAll { $0 === current }
                archive?.removeAll { $0 === current }
            }
            return nil
        }
        if let current {
            if current.text != text { current.text = text }
            if final { current.state = .completed }
            return final ? nil : current
        }
        let row = Entry(kind, text: text, state: final ? .completed : .running)
        if kind == .user, let onset {
            row.start = onset
            self.onset = nil
            if final { row.finish = .now }
        }
        append(row)
        return final ? nil : row
    }

    @discardableResult
    package func begin(_ name: String, arguments: String? = nil) -> UUID {
        let row = Entry(.step, text: name, state: .running)
        row.arguments = arguments
        append(row)
        return row.id
    }

    func supplyArguments(_ arguments: String?, for id: UUID) {
        guard let arguments, let row = entries.last(where: { $0.id == id }), row.arguments == nil else { return }
        row.arguments = arguments
    }

    func showPlan(_ id: UUID, status: String, path: String) {
        guard let row = entries.last(where: { $0.id == id }), row.state == .running else { return }
        row.status = status
        row.diagnostic = path
    }

    /// The decision lane can run alongside the observer, but the next input
    /// actually waits for it. Show this time in sequence, separate from key duration.
    package func parallel(_ event: SkydiveWorkActivity) {
        if event.kind == .control {
            switch event.state {
            case .started:
                guard !entries.contains(where: { $0.id == event.id }) else { return }
                append(Entry(.step, text: event.title, state: .running, id: event.id))
            case .ready: break
            case .used, .discarded, .failed:
                let state: Entry.State = event.state == .used ? .observed : event.state == .failed ? .failed : .noResult
                let label = event.state == .failed ? L10n.text("失败", "Failed") : L10n.text("未采用", "Unused")
                end(event.id, status: event.context ?? label, state: state, milliseconds: event.milliseconds)
            }
            return
        }
        if event.state == .started {
            guard !entries.contains(where: { $0.id == event.id }) else { return }
            let row = Entry(.parallel, text: event.title, state: .running, id: event.id)
            row.detail = event.context
            row.status = L10n.text("进行中", "Running")
            append(row)
            return
        }
        guard let row = entries.last(where: { $0.id == event.id && $0.kind == .parallel }),
            row.state == .running || row.state == .completed
        else { return }
        if let context = event.context { row.detail = context }
        if row.milliseconds == nil {
            row.milliseconds = event.milliseconds ?? Int((ContinuousClock.now - row.start) / .milliseconds(1))
        }
        switch event.state {
        case .started: break
        case .ready:
            row.status = L10n.text("已就绪", "Ready")
            row.state = .completed
        case .used:
            row.status =
                event.kind == .review && event.detail == "finding"
                ? L10n.text("已传给决策模型", "Passed to the decision model")
                : L10n.text("主任务已采用", "Used by main task")
            row.state = .observed
            if row.commandID == nil { row.commandID = commandID }
        case .discarded:
            row.status = L10n.text("未采用", "Unused")
            row.state = .noResult
        case .failed:
            row.status = L10n.text("失败", "Failed")
            row.state = .failed
        }
    }

    package func end(
        _ id: UUID, status: String, failed: Bool = false, milliseconds: Int? = nil, outputSummary: String? = nil
    ) {
        end(
            id, status: status, state: failed ? .failed : .completed, milliseconds: milliseconds,
            outputSummary: outputSummary)
    }

    func updateContext(_ id: UUID, status: String) {
        guard let row = entries.last(where: { $0.id == id }), row.text == "desktop_context",
            row.commandID == commandID, row.state == .observed
        else { return }
        row.status = status
        row.outputSummary = status
    }

    /// A failed turn does not retroactively change a successful tool receipt.
    func markTaskFailed(at id: UUID) {
        entries.last(where: { $0.id == id })?.taskFailed = true
    }

    func confirmTyping(_ id: UUID) {
        guard let row = entries.last(where: { $0.id == id }), row.text == "desktop_type",
            row.state == .uncertain || row.state == .dispatched
        else { return }
        row.status = L10n.text("文字已核实", "Text verified")
        row.diagnostic = nil
        row.activity = .action
        row.state = .completed
    }

    func end(
        _ id: UUID, status: String, state: Entry.State, activity: Entry.Activity? = nil,
        diagnostic: String? = nil, milliseconds: Int?, outputSummary: String? = nil
    ) {
        guard let row = entries.last(where: { $0.id == id }), row.kind == .step, row.state == .running else { return }
        row.status = status
        row.milliseconds = milliseconds
        row.activity = activity
        row.diagnostic = diagnostic
        row.outputSummary = outputSummary
        row.state = state
    }

    package func cancel(preservingDraft: Bool = false, notice: String? = nil) {
        // A superseding command is already transcribed before the old one is cancelled.
        pendingSpeech = preservingDraft ? Array(pendingSpeech.suffix(1)) : []
        if !preservingDraft {
            onset = nil
            transcribing("")
        }
        response = nil
        for row in entries where row.kind == .parallel && (row.state == .running || row.state == .completed) {
            if row.milliseconds == nil { row.milliseconds = Int((ContinuousClock.now - row.start) / .milliseconds(1)) }
            row.status = L10n.text("未采用", "Unused")
            row.state = .noResult
        }
        for entry in entries where entry.state == .running && entry !== draft {
            entry.state = .cancelled
            entry.status =
                entry.kind == .assistant
                ? L10n.text("回复未完成", "Partial reply") : L10n.text("已中断", "Interrupted")
        }
        // The model may be between tools. Keep one explanation outside the
        // disclosure group, even when every visible step already has a receipt.
        if let notice { append(Entry(.notice, text: notice, state: .cancelled)) }
    }

    package func clear() {
        onset = nil
        draft = nil
        pendingSpeech.removeAll()
        response = nil
        entries.removeAll()
        commandID = nil
        archive = nil
    }
}

extension SkydiveLiveChat.Entry {
    fileprivate func record(since origin: ContinuousClock.Instant) -> SkydiveChatRecord.Row {
        .init(
            id: id, kind: kind.rawValue, text: text, detail: detail, state: state.rawValue,
            activity: activity?.rawValue, status: status, diagnostic: diagnostic, taskFailed: taskFailed,
            milliseconds: milliseconds, startOffsetMS: Int((start - origin) / .milliseconds(1)),
            endOffsetMS: Int(((finish ?? start) - origin) / .milliseconds(1)),
            associatedOffsetMS: associated.map { Int(($0 - origin) / .milliseconds(1)) }, commandID: commandID,
            arguments: arguments, outputSummary: outputSummary, requestedScreenPoints: requestedScreenPoints,
            inputImages: inputImages)
    }

    package convenience init(record: SkydiveChatRecord.Row) {
        self.init(
            Kind(rawValue: record.kind) ?? .notice, text: record.text,
            state: State(rawValue: record.state) ?? .noResult, id: record.id)
        activity = record.activity.flatMap(Activity.init(rawValue:))
        status = record.status
        // Older local archives may also have a separate step description.
        let usesDetail = kind == .parallel || kind == .reflection
        let descriptions = [usesDetail ? nil : record.detail, record.diagnostic].compactMap { $0 }.filter {
            !$0.isEmpty
        }
        diagnostic = descriptions.isEmpty ? nil : descriptions.joined(separator: "\n")
        if usesDetail { detail = record.detail }
        taskFailed = record.taskFailed
        milliseconds = record.milliseconds
        commandID = record.commandID
        arguments = record.arguments
        requestedScreenPoints = record.requestedScreenPoints
        outputSummary = record.outputSummary
    }
}

extension SkydiveWorkActivity {
    fileprivate var title: String {
        switch kind {
        case .prefetch: L10n.text("预读窗口控件", "Prefetch controls")
        case .surface: L10n.text("理解当前窗口", "Interpret window")
        case .review: L10n.text("核对工作区预览", "Check workspace preview")
        case .control: L10n.text("判断下一步", "Choose next action")
        case .prediction: L10n.text("提前规划第一步", "Predict first action")
        case .anticipation: L10n.text("预判下一步", "Anticipate next step")
        case .recovery: L10n.text("分析失败原因", "Analyze failed action")
        case .continuation: L10n.text("规划后续步骤", "Plan follow-up steps")
        case .guide: L10n.text("预加载应用知识", "Load app knowledge")
        case .skill: L10n.text("复用已验证技能", "Reuse verified skill")
        case .learn: L10n.text("学习应用操作", "Learn app controls")
        case .repair: L10n.text("复核操作路径", "Reassess learned steps")
        }
    }

    fileprivate var context: String? {
        if kind == .anticipation || kind == .prediction {
            switch detail {
            case "speech_changed": return L10n.text("语音内容已更新", "Speech updated")
            case "no_proposal": return L10n.text("没有可提前执行的操作", "No action proposed")
            case "receipt": return L10n.text("随操作结果交给主模型", "Included with action result")
            case "timeout": return L10n.text("预判已过期", "Prediction expired")
            case "superseded": return L10n.text("已开始后续操作", "Next action already started")
            case "context_changed": return L10n.text("控件或焦点已改变", "Controls or focus changed")
            default: return detail
            }
        }
        guard kind == .review || kind == .control else { return detail }
        switch detail {
        case "timeout": return L10n.text("判断超时", "Decision timed out")
        case "superseded": return L10n.text("画面变化，重新判断", "View changed, reassessing")
        case "handoff": return L10n.text("交回主模型", "Returned to planner")
        case "reassess": return L10n.text("调整策略", "Reassess strategy")
        case "input": return L10n.text("已选定操作", "Action selected")
        case "invalid_choice": return L10n.text("指令格式有误，已丢弃并重新判断", "Invalid action discarded. Reassessing the view.")
        case "progress_observed": return L10n.text("已确认进展，重新选择动作", "Choosing a new action from observed progress")
        case "new_evidence": return L10n.text("根据新发现重新判断", "Reassessing new evidence")
        case "anticipating": return L10n.text("按键期间预判下一步", "Planning during key hold")
        case "anticipated": return L10n.text("松键后核对并采用预判", "Used prediction after release check")
        case "finding": return L10n.text("已提供新线索", "Observation passed on")
        case "noFinding": return L10n.text("没有新线索", "No new finding")
        case "met": return L10n.text("画面符合目标", "Preview matches goal")
        case "mismatch": return L10n.text("画面与目标不符", "Preview differs from goal")
        case "unknown": return L10n.text("画面证据不足", "Inconclusive preview")
        default: return nil
        }
    }
}
