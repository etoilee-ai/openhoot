import Foundation
import OpenHootContracts

/// One transport per call. Resolve every step before posting the first event.
/// A condition, a future reference or a change of window keeps the entire call on MCP.
@MainActor
enum SkydiveNativeInput {
    typealias Window = SkydiveLiveFrames.Window
    typealias Pointer = @MainActor (SkydivePointerEvent) -> Void

    case key(SkydiveWindowKey)
    case literal(String)
    case pointer(SkydiveNativePointer)

    func perform(
        in window: Window, permit: SkydiveInputPermit, pointer: Pointer?, valid: @MainActor () -> Bool
    ) async -> SkydiveOutcome {
        switch self {
        case .key(let key):
            guard key.post(in: window, valid: valid) else {
                return .retryableObservation("KEY_DISPATCH_BLOCKED No key sent. Check foreground and keyboard access.")
            }
            pointer?(.init(.key, keys: [key.combo]))
            return .delivered("Key dispatched to foreground window w-\(window.id). Effect unverified.")
        case .literal(let text):
            let result = SkydiveWindowTyping.typeLiteral(text, in: window, valid: valid)
            if case .delivered = result { pointer?(.init(.typing)) }
            return result
        case .pointer(let action):
            return await action.perform(permit: permit, pointer: pointer, valid: valid)
        }
    }
}

@MainActor
struct SkydiveNativeBatch {
    struct Step {
        let name: String
        let input: SkydiveNativeInput
    }

    let steps: [Step]
    let timeout: Duration

    init?(
        _ entries: [[String: Any]], fields: [String: Any], in window: SkydiveLiveFrames.Window,
        literal: String?, firstKey: SkydiveWindowKey?
    ) {
        guard (1...64).contains(entries.count),
            Set(fields.keys).isSubset(of: ["commands_json", "stop_on_error", "timeout_ms"]),
            fields["stop_on_error"] as? Bool == true,
            let ms = fields["timeout_ms"] as? Int, (1...38_000).contains(ms)
        else { return nil }
        timeout = .milliseconds(ms)
        var actions = [Step]()
        for (index, entry) in entries.enumerated() {
            guard let name = entry["command"] as? String, let args = entry["args"] as? [String: Any] else { return nil }
            let input: SkydiveNativeInput
            switch name {
            case "press":
                let key =
                    index == 0
                    ? firstKey
                    : SkydiveWindowKey(
                        .init(target: "desktop_press"), fields: args, foregroundPID: window.pid,
                        owners: SkydiveApplications.owners)
                guard let key, key.targets(window) else { return nil }
                input = .key(key)
            case "type":
                guard index == 0, let literal else { return nil }
                input = .literal(literal)
            default:
                let tool = "desktop_" + name.replacingOccurrences(of: "-", with: "_")
                guard let pointer = SkydiveNativePointer(tool, fields: args, in: window) else { return nil }
                input = .pointer(pointer)
            }
            actions.append(.init(name: name, input: input))
        }
        steps = actions
    }

    /// Yield to speech cancellation and live observations, never wait for an
    /// acknowledgement of a previous step. Preserve the exact posted prefix.
    func run(
        valid: () -> Bool,
        completed: () -> Void = {},
        dispatch: (SkydiveNativeInput, ContinuousClock.Instant) async -> SkydiveOutcome
    ) async -> SkydiveOutcome {
        let deadline = ContinuousClock.now + timeout
        var results = [[Any]]()
        var stop: String?
        for (index, step) in steps.enumerated() {
            if index > 0 { await Task.yield() }
            guard !Task.isCancelled, valid(), .now < deadline else {
                stop = .now >= deadline ? "deadline" : "target_changed"
                break
            }
            let result = await dispatch(step.input, deadline)
            switch result {
            case .delivered:
                results.append([index, step.name, "delivered_unverified"])
            case .verified:
                results.append([index, step.name, "delivered_verified"])
            case .partialGesture(completed: 0, started: 1, total: 1) where step.name == "drag":
                // Preserve the player's mouse-up guarantee, including on the first step.
                return .interruptedBatch(completed: index, total: steps.count)
            case .blocked, .retryableObservation:
                if index == 0 { return result }
                results.append([index, step.name, "not_delivered", "INPUT_BLOCKED"])
                stop = "stop_on_error"
            default:
                if index == 0 { return result }
                return .uncertain(
                    "Steps 0..<\(index) posted. Step \(index) (\(step.name)) may be partial. Later steps did not run.")
            }
            if stop != nil { break }
        }
        guard !results.isEmpty else { return .retryableObservation("Batch expired before dispatch. No input sent.") }
        var report: [String: Any] = [
            "total": steps.count, "completed": results.count, "not_started": steps.count - results.count,
            "failed": stop == "stop_on_error" ? 1 : 0, "status": stop == nil ? "dispatched" : "partial",
            "columns": ["index", "command", "delivery", "error_if_any"], "results": results,
        ]
        report["stopped"] = stop
        guard let data = try? JSONSerialization.data(withJSONObject: report, options: .sortedKeys) else {
            return .uncertain("Batch receipt unavailable. Inspect the result before taking further action.")
        }
        if stop == nil { completed() }
        return .delivered(String(decoding: data, as: UTF8.self))
    }
}
