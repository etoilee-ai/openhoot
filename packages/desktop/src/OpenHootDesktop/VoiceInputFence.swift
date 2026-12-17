import AppKit
import Carbon.HIToolbox
import OpenHootConnectorContracts
import Synchronization

/// Lives only for the calls issued by one accepted model response. Preserve
/// hardware and speech baselines across the gaps between native calls.
@MainActor
final class VoiceInputFence {
    @TaskLocal nonisolated static var current: VoiceInputFence?
    @TaskLocal nonisolated static var draftApp: Int?
    @TaskLocal nonisolated static var confirmedLaunch: Int?
    nonisolated let input = ActInput()
    // AX helpers run on a serial executor. Share only the live window identity,
    // never the text or selection of the response's keyboard snapshot.
    private nonisolated let window = Mutex<VoiceKeyboardWindow?>(nil)
    nonisolated var keyboardWindow: VoiceKeyboardWindow? { window.withLock { $0 } }
    private var epoch: UInt64?
    private var previous: Snapshot?
    private var pending: Snapshot?

    typealias Target = VoiceKeyboardTarget<UInt32>
    private typealias Snapshot = VoiceKeyboardTarget<VoiceKeyboardElement>

    private static var stale: LocalToolError {
        LocalToolError("Unverified input destination or effect. Skipped the next action. Inspect before continuing.")
    }

    private static func checkFront(_ pid: pid_t) throws {
        try Task.checkCancellation()
        guard RunningApps.isFrontmost(pid), !IsSecureEventInputEnabled(),
            CGEventSource.flagsState(.combinedSessionState)
                .intersection([.maskCommand, .maskAlternate, .maskControl, .maskShift]).isEmpty
        else {
            VoiceDiagnostics.record("keyboard_front")
            throw stale
        }
    }

    private static func snapshot(_ elements: AppElements, pid: pid_t) async throws -> Snapshot {
        try checkFront(pid)
        let target = try await elements.run { try $0.voiceKeyboardTarget(pid: pid) }
        try checkFront(pid)
        return target
    }

    func begin(_ tool: String, args: LocalToolArguments, ticket: UInt64, elements: AppElements) async throws {
        if let epoch, epoch != ticket {
            VoiceDiagnostics.record("keyboard_epoch", tool: tool)
            throw ActInterruption.guidance
        }
        let first = epoch == nil
        epoch = ticket
        if first && tool == "open" { return }
        guard first || previous != nil else {
            VoiceDiagnostics.record("keyboard_no_evidence", tool: tool)
            throw Self.stale
        }
        let app = try RunningApps.resolve(tool == "open" ? nil : args.strings["app"])
        let now: Snapshot
        do {
            now = try await Self.snapshot(elements, pid: app.pid)
        } catch ActInterruption.changed("Focus") {
            VoiceControlReceipt.current?.markMissingFocus()
            throw ActInterruption.changed("Focus")
        }
        guard first || previous == now else {
            VoiceDiagnostics.record("keyboard_transition", tool: tool)
            throw Self.stale
        }
        if tool == "type_text" || (tool == "write_content" && args.strings["target"] == "cursor") {
            guard now.editable, now.focus != nil else {
                VoiceControlReceipt.current?.markMissingFocus()
                throw ActInterruption.changed("Focus")
            }
        }
        if tool == "press_key", now.focus == nil {
            // An app shortcut can work with only the window focused. Direct
            // input or a submit key must have an identifiable recipient.
            let chord = try KeyChord(args.text("key"))
            guard !chord.reachesBackground, !chord.presses else {
                VoiceControlReceipt.current?.markMissingFocus()
                throw ActInterruption.changed("Focus")
            }
        }
        previous = nil
        pending = tool == "open" ? nil : now
        let bound = pending.map { VoiceKeyboardWindow(pid: $0.pid, window: $0.window) }
        window.withLock { $0 = bound }
    }

    func checkDestination(_ app: RunningApp) throws {
        guard let pending, app.pid == pending.pid else { throw Self.stale }
        try Self.checkFront(app.pid)
        // Recheck the actual recipient immediately before posting, even after
        // the last asynchronous verification on the Accessibility queue.
        let destination = try VoiceKeyboardElement.destination(pid: app.pid)
        guard pending.matchesDestination(window: destination.window, focus: destination.focus) else {
            VoiceDiagnostics.record("keyboard_destination_changed")
            throw Self.stale
        }
        try Self.checkFront(app.pid)
    }

    func verify(_ app: RunningApp, elements: AppElements) async throws {
        guard let pending, pending.pid == app.pid,
            try await Self.snapshot(elements, pid: app.pid) == pending
        else {
            VoiceDiagnostics.record("keyboard_snapshot_changed")
            throw Self.stale
        }
    }

    /// A completed write stays completed. Missing evidence invalidates only
    /// the next prediction, so a failed read cannot cause a duplicate post.
    func opened(_ app: RunningApp, elements: AppElements) async {
        previous = try? await Self.snapshot(elements, pid: app.pid)
    }

    func finish(
        _ app: RunningApp, elements: AppElements, change: WindowChange, typed: String? = nil, key: KeyChord? = nil
    ) async {
        guard let start = pending, let end = try? await Self.snapshot(elements, pid: app.pid),
            start.accepts(end, typed: typed, changed: change.compared && change.changed, key: key)
        else { return }
        previous = end
    }
}
