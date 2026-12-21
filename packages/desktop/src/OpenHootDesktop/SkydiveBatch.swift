import Foundation
import OpenHootContracts

extension SkydiveDesktopServer {
    /// Only references the current surface actually exposed may enter a call,
    /// whether the planner sends one operation or several together.
    struct ControlReferences {
        private(set) var entries = [[String: Any]]()
        private(set) var all = [String]()
        private(set) var typing = [String]()

        init(_ name: String, fields: [String: Any]) {
            if name == "desktop_batch", let json = fields["commands_json"] as? String,
                let steps = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]]
            {
                entries = steps
                for step in steps {
                    if let args = step["args"] as? [String: Any] {
                        collect(args, type: step["command"] as? String == "type")
                    }
                }
            } else {
                collect(fields, type: name == "desktop_type")
            }
        }

        private mutating func collect(_ fields: [String: Any], type: Bool) {
            all += ["ref_id", "root", "from", "to", "element"].compactMap { fields[$0] as? String }
            if type, let ref = fields["ref_id"] as? String { typing.append(ref) }
        }
    }

    struct BatchRead: Sendable {
        let commands: [String]
        let single: Bool

        init?(_ json: String?) {
            guard let json, let steps = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]],
                let last = steps.last, let name = last["command"] as? String, name == "snapshot" || name == "find"
            else { return nil }
            commands = steps.compactMap { $0["command"] as? String }
            guard commands.count == steps.count else { return nil }
            let args = last["args"] as? [String: Any]
            single = args?["first"] as? Bool == true || args?["last"] as? Bool == true || args?["nth"] != nil
        }
    }

    struct BatchReceipt: Sendable {
        let receipt: SkydiveOutcome
        var observation: (controls: SkydiveMCPControls, outcome: SkydiveOutcome)?
        var inputEvents = [SkydivePointerEvent]()
    }

    /// The outer MCP reply says only that the batch ran. It is non-atomic. Even a
    /// failed entry can have delivered input, and later entries may still have run.
    nonisolated static func batchResult(
        _ body: Any, change: String? = nil, read: BatchRead? = nil, front: SkydiveLiveFrames.Window? = nil,
        commands: String? = nil
    ) throws -> BatchReceipt {
        typealias Object = [String: Any]
        let invalid = BatchReceipt(
            receipt: .uncertain(
                "Incomplete batch receipt. Inspect the effects without replaying the batch."))
        func count(_ raw: Any?) -> Int? {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                let value = raw as? Int, (0...64).contains(value)
            else { return nil }
            return value
        }
        guard let batch = body as? Object, let entries = batch["results"] as? [Object],
            let total = count(batch["total_entries"]), !entries.isEmpty, entries.count <= total,
            let completed = count(batch["completed_entries"]), let skipped = count(batch["not_started_entries"]),
            total == completed + skipped
        else { return invalid }
        var report: Object = ["total": total, "completed": completed, "not_started": skipped]
        if let stopped = batch["stopped"] {
            guard let stop = stopped as? Object, let reason = stop["reason"] as? String,
                ["deadline", "stop_on_error", "pre_action_baseline_failed", "output_limit"].contains(reason)
            else { return invalid }
            report["stopped"] = reason
        } else if total != entries.count {
            return invalid
        }

        var ran = 0
        var failed = 0
        var written = false
        var unverified = false
        var uncertain = false
        var notDelivered = false
        var refusedControl: Int?
        var results = [[Any]]()
        var observations = [String: Object]()
        var confirmedInputs = [(index: Int, command: String)]()
        for (index, entry) in entries.enumerated() {
            guard count(entry["index"]) == index, let name = entry["command"] as? String,
                name.wholeMatch(of: #/[a-z][a-z0-9_-]{0,31}/#) != nil,
                let ok = entry["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(),
                let execution = entry["execution"] as? String,
                execution == "completed" || (execution == "not_started" && !ok.boolValue)
            else { return invalid }
            let read = SkydiveAction.readOnlyTools.contains("desktop_" + name.replacingOccurrences(of: "-", with: "_"))
            let payload = entry[ok.boolValue ? "data" : "error"]
            guard let payload, entry[ok.boolValue ? "error" : "data"] == nil else { return invalid }
            let fields = payload as? Object
            let disposition = fields?["disposition"] as? Object
            let delivery = disposition?["delivery"] as? String
            var result: [Any] = [index, name]
            if execution == "not_started" {
                guard delivery == "not_delivered" else { return invalid }
                result.append("not_started")
            } else {
                ran += 1
                if read {
                    result.append(ok.boolValue ? "observed" : "read_failed")
                } else {
                    let retry = disposition?["retry"] as? String
                    switch (delivery, retry) {
                    case ("delivered_verified", "unsafe"), ("delivered_unverified", "unsafe"):
                        written = true
                        if delivery == "delivered_unverified" { unverified = true }
                        result.append(delivery ?? "unknown")
                        // A failed step may have posted only part of its input.
                        // Keep its delivery status, but don't depict a completed gesture.
                        if ok.boolValue { confirmedInputs.append((index, name)) }
                    case ("not_delivered", "safe"):
                        notDelivered = true
                        result.append("not_delivered")
                    default:
                        uncertain = true
                        result.append("unknown")
                    }
                }
            }
            if !ok.boolValue {
                failed += 1
                if name == "wait" { report["failed_condition_index"] = index }
                guard let code = fields?["code"] as? String, code.wholeMatch(of: #/[A-Z][A-Z_0-9]{0,31}/#) != nil
                else { return invalid }
                // A refused control can stop the batch before its planned read.
                // Preserve the failed step, never substitute a new input for it.
                if failed == 1, !read, execution == "completed", delivery == "not_delivered",
                    disposition?["retry"] as? String == "safe", let fields,
                    let refusal = MCPRefusal(failure: fields), refusal.canReviseProposal(batch: true)
                {
                    refusedControl = index
                }
                if execution == "completed", let fields, MCPRefusal.isProtectedShortcut(entry, failure: fields) {
                    // Annotate only this step. Earlier input may already have
                    // landed, so never convert the whole batch to a refusal.
                    result.append(MCPRefusal.shortcutBlocked.rawValue)
                    report["shortcut_policy"] = MCPRefusal.shortcutBlocked.message
                } else {
                    result.append(code)
                }
            } else if read {
                // Never include a whole AX tree, stale references, a typed value or an
                // error message. Large early results must not hide later failures.
                var facts = Object()
                if let list = payload as? [Any] { facts["count"] = list.count }
                for key in [
                    "count", "total_matches", "truncated", "complete", "ref_count", "matched", "found",
                    "result", "value", "elapsed_ms", "waited_ms",
                ] {
                    if let value = fields?[key] as? NSNumber { facts[key] = value }
                }
                if !facts.isEmpty { observations[String(index)] = facts }
            }
            results.append(result)
        }
        guard ran == completed else { return invalid }
        let partial = notDelivered || failed > 0 || skipped > 0 || report["stopped"] != nil
        report["failed"] = failed
        if uncertain {
            report["status"] = "uncertain"
        } else if partial {
            report["status"] = written ? "partial" : "failed"
            if let refusedControl, refusedControl + 1 == completed {
                report["refused_control_index"] = refusedControl
            }
        } else {
            report["status"] = written ? "dispatched" : "no_write"
        }
        if written { report["window_changes_during_input_xywh"] = change }
        report["columns"] = ["index", "command", "delivery", "error_if_any"]
        report["results"] = results
        if !observations.isEmpty { report["observations"] = observations }
        func summary(_ report: Object) throws -> String? {
            var data = try JSONSerialization.data(withJSONObject: report, options: .sortedKeys)
            if data.count > 8192, report["observations"] != nil {
                var compact = report
                compact["observations"] = nil
                data = try JSONSerialization.data(withJSONObject: compact, options: .sortedKeys)
            }
            return data.count <= 8192 ? String(decoding: data, as: UTF8.self) : nil
        }
        guard let plain = try summary(report) else { return invalid }
        // Match delivered steps to requested arguments. Never echo provider text.
        var inputEvents = [SkydivePointerEvent]()
        if !confirmedInputs.isEmpty, let commands,
            let rows = try? JSONSerialization.jsonObject(with: Data(commands.utf8)) as? [Object], rows.count == total
        {
            for (index, name) in confirmedInputs {
                let tool = "desktop_" + name.replacingOccurrences(of: "-", with: "_")
                guard rows[index]["command"] as? String == name, let args = rows[index]["args"] as? Object,
                    let event = SkydivePointerEvent.feedback(for: tool, fields: args)
                else { continue }
                inputEvents.append(event)
            }
        }
        if uncertain { return BatchReceipt(receipt: .uncertain(plain), inputEvents: inputEvents) }
        if partial {
            return BatchReceipt(
                receipt: written ? .delivered(plain) : .retryableObservation(plain), inputEvents: inputEvents)
        }
        func outcome(_ text: String) -> SkydiveOutcome { unverified ? .delivered(text) : .verified(text) }
        var reply = BatchReceipt(receipt: outcome(plain), inputEvents: inputEvents)

        // In 1.4.1 each completed entry is a standalone envelope. Only the requested
        // final read can still be current. Keep the receipt even if that read is unusable.
        guard let front, let read, read.commands.count == entries.count,
            zip(read.commands, entries).allSatisfy({ $1["command"] as? String == $0 }),
            let command = read.commands.last, let last = entries.last,
            let bytes = try? JSONSerialization.data(withJSONObject: last),
            let controls = try? SkydiveMCPControls(
                bytes, command: command, pid: front.pid, single: read.single, frontWindow: front),
            case .verified(let text) = controls.outcome
        else { return reply }
        // Publish the references and their text together or neither. Never truncate a
        // label or let optional observation details displace an entry's delivery status.
        report["controls"] = text
        if let enriched = try summary(report) { reply.observation = (controls, outcome(enriched)) }
        return reply
    }
}
