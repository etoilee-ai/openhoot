import Darwin
import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootInterface
import Synchronization

/// One private stdio session. Serialize desktop calls so an action cannot overtake the observation before it.
@MainActor
package final class SkydiveMCPClient {
    private struct Request {
        let id: String
        let name: String?
        let arguments: Data
        let headed: Bool
        let permit: SkydiveInputPermit?
        let result: CheckedContinuation<Data, Error>
    }

    private let executable: URL?
    private let timeoutOverride: Duration?
    private var home: MCPHome?
    private var connections = [Bool: MCPConnection]()
    private var pending = [Request]()
    private var active: Request?
    private var deadline: Task<Void, Never>?
    private let pointer = SkydivePointerTargets()

    package var onPointer: (@MainActor (SkydivePointerEvent) -> Void)? {
        get { pointer.onPointer }
        set { pointer.onPointer = newValue }
    }

    package var nativePointerVisible: Bool { pointer.nativePointerVisible }

    /// An Escape delivered to the foreground app can also reach the global
    /// interrupt monitor. Attribute it to an executor without a time-based mute.
    package func generatedEscape(sourcePID: Int32, tag: Int64 = 0) -> Bool {
        if sourcePID == getpid() { return tag == SkydiveWindowKey.escapeTag }
        guard sourcePID > 0, let executable, !connections.isEmpty else { return false }
        let cli = executable.resolvingSymlinksInPath()
        return connections.values.contains { connection in
            guard let server = connection.runningPID else { return false }
            return Self.ownsKeySource(sourcePID, server: server, cli: cli) { pid in
                RuntimeLease.Owner.process(pid).map { ($0.parentPID, $0.executable) }
            }
        }
    }

    /// agent-desktop 1.4.1 spawns a fresh copy of the CLI per MCP call.
    /// The bundled helper may be a child of that worker or of the server itself.
    nonisolated static func ownsKeySource(
        _ pid: Int32, server: Int32, cli: URL, lookup: (Int32) -> (parent: Int32, path: String)?
    ) -> Bool {
        guard pid > 0, server > 0, let source = lookup(pid) else { return false }
        if source.path == cli.path { return pid == server || source.parent == server }
        let helper = cli.deletingLastPathComponent().appending(path: "agent-desktop-macos-helper")
        guard source.path == helper.path, source.parent > 0 else { return false }
        if source.parent == server { return true }
        guard let worker = lookup(source.parent) else { return false }
        return worker.parent == server && worker.path == cli.path
    }

    func resetPointerTargets(_ points: [String: CGPoint] = [:]) {
        pointer.reset(restoring: points)
    }

    init(
        executable: URL? = Bundle.main.executableURL?.deletingLastPathComponent().appending(path: "agent-desktop"),
        timeout: Duration? = nil
    ) {
        self.executable = executable
        timeoutOverride = timeout
    }

    /// A native batch owns a single deadline for all entries. Leave time for
    /// returning the receipt before the helper closes an unresponsive call.
    func callTimeout(_ name: String?, arguments: Data = Data()) -> Duration {
        if name == "desktop_batch" { return min(timeoutOverride ?? .seconds(40), .seconds(40)) }
        if name == "desktop_wait", timeoutOverride == nil,
            let fields = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any],
            let ms = (fields["ms"] ?? fields["timeout"]) as? Int, ms > 0
        {
            // The outer action deadline is 45 seconds. Allow time for the
            // receipt instead of killing the worker during an intentional wait.
            return max(.seconds(8), .milliseconds(min(ms, SkydiveMCPCatalog.maxWaitMS) + 2_000))
        }
        return timeoutOverride ?? .seconds(8)
    }

    func tools() async throws -> Data {
        try await request(nil, arguments: Data(), headed: true)
    }

    /// The first AX query starts the desktop worker. Use the existing, idle
    /// connection only. The caller must bind any result to its original scene.
    func primeAccessibility(_ arguments: Data) async -> Data? {
        guard active == nil, pending.isEmpty, connections[true] != nil else { return nil }
        return try? await request("desktop_snapshot", arguments: arguments, headed: true)
    }

    package typealias Completion = @MainActor (_ succeeded: Bool, _ milliseconds: Int, _ summary: String) -> Void
    package var willCall: (@MainActor (String, Data?) -> Completion?)?

    var snapshot: PointerGeometry.Snapshot? {
        home.map { .init(home: $0.url, session: pointer.session) }
    }

    func call(_ name: String, arguments: Data, semantic: Bool = false, permit: SkydiveInputPermit? = nil)
        async throws -> Data
    {
        let start = ContinuousClock.now
        let finish = willCall?(name, arguments)
        func elapsed() -> Int { Int((ContinuousClock.now - start) / .milliseconds(1)) }
        // A focused editor or known button can use its accessibility action
        // directly. A failed dispatch must never trigger a second physical input.
        let foreground = !(semantic && (name == "desktop_type" || name == "desktop_click"))
        do {
            let output = try await request(name, arguments: arguments, headed: foreground, permit: permit)
            finish?(true, elapsed(), SkydiveMCPResponse.summary(output))
            return output
        } catch {
            finish?(false, elapsed(), SkydiveMCPResponse.readFailure(error))
            throw error
        }
    }

    func close() {
        stop(CancellationError())
    }

    /// Keep temporary exports under the private session. A cancelled CLI child can recreate
    /// its output directory. MCPHome removes it again when the last server exits.
    func temporaryRoot() throws -> URL {
        guard let home else { throw MCPError.unavailable }
        return home.url
    }

    func cancelBatch(ownedBy permit: SkydiveInputPermit) {
        guard active?.name == "desktop_batch", active?.permit === permit else { return }
        // Already posted entries have an unknown outcome. Never replay them.
        stop(CancellationError())
    }

    private func request(_ name: String?, arguments: Data, headed: Bool, permit: SkydiveInputPermit? = nil) async throws
        -> Data
    {
        try Task.checkCancellation()
        let id = UUID().uuidString
        let data: Data = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { result in
                pending.append(
                    Request(id: id, name: name, arguments: arguments, headed: headed, permit: permit, result: result))
                startNext()
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
        try Task.checkCancellation()
        return data
    }

    private func cancel(_ id: String) {
        if active?.id == id {
            stop(CancellationError())
        } else if let index = pending.firstIndex(where: { $0.id == id }) {
            pending.remove(at: index).result.resume(throwing: CancellationError())
        }
    }

    private func stop(_ error: any Error) {
        pointer.close()
        deadline?.cancel()
        deadline = nil
        for (mode, connection) in connections {
            connection.shutdown(id: active?.headed == mode ? active?.id : nil)
        }
        connections.removeAll()
        home?.remove()
        home = nil
        active?.result.resume(throwing: error)
        active = nil
        for queued in pending { queued.result.resume(throwing: CancellationError()) }
        pending.removeAll()
    }

    private func startNext() {
        guard active == nil, !pending.isEmpty else { return }
        let request = pending.removeFirst()
        active = request
        let fresh = connections[request.headed] == nil
        do {
            guard let executable else { throw MCPError.unavailable }
            let directory = try home ?? MCPHome()
            home = directory
            let server =
                try connections[request.headed]
                ?? MCPConnection(executable: executable, headed: request.headed, home: directory)
            connections[request.headed] = server
            pointer.begin(request.name, arguments: request.arguments, headed: request.headed)
            let timeout = callTimeout(request.name, arguments: request.arguments)
            deadline = Task { [weak self] in
                do { try await Task.sleep(for: timeout) } catch { return }
                if self?.active?.id == request.id { self?.stop(MCPError.timeout) }
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let result = Result {
                    if fresh {
                        do { try server.initialize() } catch { throw MCPError.invalidResponse }
                    }
                    return try server.execute(
                        request.name, arguments: request.arguments, id: request.id, permit: request.permit)
                }
                Task { @MainActor in self.finish(request.id, result) }
            }
        } catch {
            stop(MCPError.unavailable)
        }
    }

    private func finish(_ id: String, _ result: Result<Data, Error>) {
        guard let request = active, request.id == id else { return }
        if case .failure(let error) = result, error as? MCPError != .rejected, !(error is MCPRefusal),
            !(error is MCPUnconfirmedFailure), !(error is MCPTypingFailure), !(error is SkydiveInputPermit.Withdrawn)
        {
            stop(error as? MCPError ?? MCPError.invalidResponse)
            return
        }
        deadline?.cancel()
        deadline = nil
        active = nil
        pointer.finish(request.name, result: try? result.get(), home: home?.url)
        request.result.resume(with: result)
        startNext()
    }
}

private enum MCPError: Error { case unavailable, rejected, invalidResponse, timeout }

/// A recognized failure alone never proves that a write was not delivered.
struct MCPUnconfirmedFailure: Error {
    let reason: MCPRefusal
    let focusOnly: Bool
}

/// These are receipts for a single native text insertion. No field text or
/// arbitrary error message crosses the transport boundary.
enum MCPTypingFailure: Error {
    case focusOnly
    case incomplete(confirmed: Int?, requested: Int)

    init?(_ body: [String: Any], failure: [String: Any], arguments: [String: Any]) {
        guard body["version"] as? String == "2.7", body["command"] as? String == "type",
            body["data"] == nil, arguments["interval_ms"] == nil,
            let text = arguments["text"] as? String, !text.isEmpty,
            let disposition = failure["disposition"] as? [String: Any],
            disposition["delivery"] as? String == "delivered_unverified", disposition["retry"] as? String == "unsafe"
        else { return nil }
        let details = failure["details"] as? [String: Any]
        let post = details?["post_state"] as? [String: Any]
        let satisfied = details?["postcondition_satisfied"] as? NSNumber
        if details?["postcondition_satisfied"] != nil {
            guard let satisfied, CFGetTypeID(satisfied) == CFBooleanGetTypeID(), !satisfied.boolValue else {
                return nil
            }
        }
        // agent-desktop 1.4.1 marks AXFocused as dispatched before waiting for
        // the editor. This specific pre-keyboard timeout has no structured kind.
        // A paced invocation or a nested failure may already have sent keys.
        if failure["code"] as? String == "TIMEOUT",
            failure["message"] as? String == "Target element did not become focused before keyboard delivery"
        {
            // The outer action verifier can add the unchanged element state even
            // when no key was sent. Reject other metadata, including partial input.
            if failure["details"] != nil {
                guard let details, Set(details.keys).isSubset(of: ["post_state", "postcondition_satisfied"]),
                    post?["role"] is String
                else { return nil }
            }
            self = .focusOnly
            return
        }
        // A semantic write can be acknowledged even if the editor ignores it.
        // Preserve the failed postcondition separately from a transport loss.
        if failure["code"] as? String == "ACTION_FAILED",
            details?["kind"] as? String == "post_action_verification",
            let after = details?["after_action"] as? [String: Any], after["action"] as? String == "type",
            let sent = after["disposition"] as? [String: Any], sent["delivery"] as? String == "delivered_unverified",
            sent["retry"] as? String == "unsafe", post?["role"] is String, post?["value"] is String,
            details?["physical_delivery_started"] == nil
        {
            self = .incomplete(confirmed: nil, requested: text.utf16.count)
            return
        }
        func count(_ raw: Any?) -> Int? {
            guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            return raw as? Int
        }
        guard failure["code"] as? String == "TEXT_DROPPED", let details,
            let typing = details["typing"] as? [String: Any], typing["echo"] as? String == "dropped",
            let chunks = count(typing["chunks"]), chunks > 0,
            let confirmed = count(details["confirmed_units"]), confirmed == count(typing["confirmed_units"]),
            let requested = count(details["requested_units"]), requested == text.utf16.count,
            (0..<requested).contains(confirmed), details["physical_delivery_started"] == nil
        else { return nil }
        self = .incomplete(confirmed: confirmed, requested: requested)
    }
}

/// Only throw this type when the server explicitly reports non-delivery.
enum MCPRefusal: String, Error, CaseIterable {
    case policy = "POLICY_DENIED"
    case shortcutBlocked = "SHORTCUT_BLOCKED"
    case missingApp = "APP_NOT_FOUND"
    case permission = "PERM_DENIED"
    case missingElement = "ELEMENT_NOT_FOUND"
    case missingWindow = "WINDOW_NOT_FOUND"
    case staleRef = "STALE_REF"
    case missingSnapshot = "SNAPSHOT_NOT_FOUND"
    case ambiguous = "AMBIGUOUS_TARGET"
    case invalidArguments = "INVALID_ARGS"
    case unsupported = "ACTION_NOT_SUPPORTED"
    case actionFailed = "ACTION_FAILED"
    case processFocus = "PROCESS_FOCUS"
    case unresponsive = "APP_UNRESPONSIVE"
    case timeout = "TIMEOUT"
    case treeTooLarge = "TREE_TOO_LARGE"
    case unreadable
    case targetOccluded = "TARGET_OCCLUDED"
    case targetHitUnknown = "TARGET_HIT_UNKNOWN"
    case targetHidden = "TARGET_HIDDEN"
    case targetUnstable = "TARGET_UNSTABLE"
    case targetDisabled = "TARGET_DISABLED"
    case targetNotEditable = "TARGET_NOT_EDITABLE"
    case targetActionUnsupported = "TARGET_ACTION_UNSUPPORTED"

    /// Process focus is a local diagnosis that requires the entire press receipt.
    init?(rawValue: String) {
        guard rawValue != Self.processFocus.rawValue,
            let value = Self.allCases.first(where: { $0.rawValue == rawValue })
        else { return nil }
        self = value
    }

    init?(failure: [String: Any]) {
        // Local diagnoses are never authoritative wire error codes.
        guard let code = failure["code"] as? String, !code.hasPrefix("TARGET_"),
            let reason = Self(rawValue: code), reason != .unreadable, reason != .shortcutBlocked
        else { return nil }
        let details = failure["details"] as? [String: Any]
        // v1.4.1 reports an incomplete locator walk as TIMEOUT even when it finished quickly.
        switch (reason, details?["cause"] as? String) {
        case (.timeout, "traversal_limit"): self = .treeTooLarge
        case (.timeout, "unreadable_elements"): self = .unreadable
        case (.actionFailed, _), (.timeout, _), (.unsupported, _):
            self = details.flatMap(Self.targetFailure) ?? reason
        default: self = reason
        }
    }

    /// v1.4.1 rejects protected chords before targeting or focusing an app.
    /// Recognize only that refusal, never a general policy or permission denial.
    /// The native message contains the key combo and must not be returned.
    static func isProtectedShortcut(_ body: [String: Any], failure: [String: Any]) -> Bool {
        guard body["version"] as? String == "2.7", body["command"] as? String == "press", body["data"] == nil,
            failure["code"] as? String == Self.policy.rawValue, failure["details"] == nil,
            failure["suggestion"] as? String == "Pass --force only if the user asked for this key combo",
            let recovery = failure["recovery"] as? [String: Any],
            recovery["strategy"] as? String == "request_explicit_policy_then_retry_original",
            let disposition = failure["disposition"] as? [String: Any],
            disposition["delivery"] as? String == "not_delivered", disposition["retry"] as? String == "safe"
        else { return false }
        return true
    }

    /// Only use named checks and their outcomes. Reasons, suggestions and occluder labels can contain UI text.
    private static func targetFailure(_ details: [String: Any]) -> Self? {
        typealias Object = [String: Any]
        let last = details["last_report"] as? Object
        let refusal = details["refusal"] as? Object
        for code in [last?["code"] as? String, refusal?["code"] as? String] {
            if code == Self.permission.rawValue { return .permission }
            if code == Self.policy.rawValue { return .policy }
        }
        let preflight = last?["phase"] as? String == "preflight" ? last?["report"] as? Object : nil
        let cause = refusal?["details"] as? Object
        guard let checks = (details["checks"] ?? preflight?["checks"] ?? cause?["checks"]) as? [Object]
        else {
            // Final macOS pointer and window hit tests report the covering element outside the checks array.
            if details["occluder_role"] != nil || details["covering_window"] != nil { return .targetOccluded }
            return nil
        }
        var result: Self?
        for item in checks {
            guard let status = item["status"] as? String, status == "fail" || status == "unknown" else { continue }
            switch item["check"] as? String {
            case "policy": return .policy
            case "receives_events":
                let hit = item["hit_test"] as? Object
                let covered = status == "fail" || item["occluder"] is Object || (hit?["occluded"] as? Int ?? 0) > 0
                result = result ?? (covered ? .targetOccluded : .targetHitUnknown)
            case "visible": result = result ?? .targetHidden
            case "stable": result = result ?? .targetUnstable
            case "enabled": result = result ?? .targetDisabled
            case "editable": result = result ?? .targetNotEditable
            case "supported_action": result = result ?? .targetActionUnsupported
            default: break
            }
        }
        return result
    }

    var message: String {
        switch self {
        case .missingApp: L10n.text("agent-desktop 未找到该应用", "agent-desktop couldn’t find the app.")
        case .policy: L10n.text("agent-desktop 策略拒绝了这次操作", "agent-desktop blocked this action by policy.")
        case .shortcutBlocked:
            L10n.text(
                "受保护的快捷键未发送。可在用户要求的范围内选择其他允许的操作。不要强制发送。",
                "Protected shortcut not sent. Choose another allowed action within the user's requested scope. Do not force the shortcut."
            )
        case .permission: L10n.text("macOS 拒绝了这次操作，请检查系统权限", "macOS denied the action. Check permissions.")
        case .missingElement: L10n.text("未找到匹配的控件", "No matching control was found.")
        case .missingWindow: L10n.text("未找到目标窗口", "No matching window was found.")
        case .staleRef, .missingSnapshot: L10n.text("控件引用已过期，需要重新读取窗口", "The reference expired. Read the window again.")
        case .ambiguous: L10n.text("匹配到多个目标，需要结合当前窗口区分。", "Several targets matched in the current window.")
        case .invalidArguments: L10n.text("工具不支持这组参数", "The tool rejected these arguments.")
        case .unsupported: L10n.text("目标不支持此操作", "This target doesn’t support that action.")
        case .actionFailed: L10n.text("agent-desktop 未能完成请求", "agent-desktop couldn’t complete the request.")
        case .processFocus:
            L10n.text("未能确认应用的键盘焦点，未发送按键。", "Couldn’t verify keyboard focus in the app. No keys were sent.")
        case .unresponsive: L10n.text("目标应用未响应", "The app isn’t responding.")
        case .timeout: L10n.text("agent-desktop 操作超时", "The agent-desktop request timed out.")
        case .treeTooLarge: L10n.text("窗口控件过多，请缩小查找范围", "Too many controls. Narrow the search.")
        case .unreadable: L10n.text("部分控件无法读取，请缩小查找范围", "Some controls couldn’t be read. Narrow the search.")
        case .targetOccluded: L10n.text("其他控件挡住了目标。", "Another control covers the target.")
        case .targetHitUnknown: L10n.text("无法确认点击会落在目标上。", "Couldn’t verify what would receive the click.")
        case .targetHidden: L10n.text("无法确认目标在窗口内可见。", "Couldn’t verify that the target is visible.")
        case .targetUnstable: L10n.text("无法确认目标位置稳定。", "The target’s position could not be confirmed.")
        case .targetDisabled: L10n.text("无法确认目标已启用。", "Couldn’t verify that the control is enabled.")
        case .targetNotEditable: L10n.text("目标不可编辑。", "The target isn’t editable.")
        case .targetActionUnsupported: L10n.text("此控件不支持所选操作。", "The control doesn’t support this action.")
        }
    }

    /// The envelope has certified non-delivery. A transient failure of a batch
    /// does not establish what happened to earlier entries in that batch.
    func canReviseProposal(batch: Bool) -> Bool {
        switch self {
        case .invalidArguments, .missingApp, .missingWindow, .missingElement, .ambiguous,
            .staleRef, .missingSnapshot, .unsupported:
            true
        case .shortcutBlocked, .actionFailed, .processFocus, .unresponsive, .timeout, .treeTooLarge, .unreadable,
            .targetOccluded,
            .targetHitUnknown,
            .targetHidden, .targetUnstable, .targetDisabled, .targetNotEditable, .targetActionUnsupported:
            !batch
        case .permission, .policy: false
        }
    }

}

/// Both modes need the same ref store. Keep the directory alive until even the last child has exited.
private final class MCPHome: Sendable {
    let url = FileManager.default.temporaryDirectory.appending(
        path: "openhoot-mcp-\(UUID())", directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }

    func remove() { try? FileManager.default.removeItem(at: url) }
    deinit { remove() }
}

/// Only the active request reads stdout. Writes and cancellation notifications share the same serial queue.
private final class MCPConnection: Sendable {
    private let process = Process()
    var runningPID: Int32? { process.isRunning ? process.processIdentifier : nil }
    private let input = Pipe()
    private let output = Pipe()
    private let writer = DispatchQueue(label: "OpenHoot.Skydive.MCP.stdin")
    private let closing = Mutex(false)

    init(executable: URL, headed: Bool, home: MCPHome) throws {
        process.executableURL = executable
        process.arguments = headed ? ["mcp", "--headed"] : ["mcp"]
        process.environment = ["AGENT_DESKTOP_HOME": home.url.path, "PATH": "/usr/bin:/bin"]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { _ in withExtendedLifetime(home) {} }
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else {
            throw MCPError.unavailable
        }
        try process.run()
    }

    deinit { try? input.fileHandleForWriting.close() }

    func shutdown(id: String?) {
        // v1.4.1 drains running calls on EOF. Send cancellation first so it also stops the tool's CLI child.
        closing.withLock { $0 = true }
        writer.async {
            if let id {
                try? self.write(["method": "notifications/cancelled", "params": ["requestId": id]])
            }
            try? self.input.fileHandleForWriting.close()
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) { [process] in
            if process.isRunning { process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [process] in
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
        }
    }

    func initialize() throws {
        let version = "2025-06-18"
        let info = try request(
            "initialize", id: UUID().uuidString,
            params: [
                "protocolVersion": version, "capabilities": [:], "clientInfo": ["name": "OpenHoot", "version": "1"],
            ])
        guard info["protocolVersion"] as? String == version,
            (info["serverInfo"] as? [String: Any])?["name"] as? String == "agent-desktop",
            (info["capabilities"] as? [String: Any])?["tools"] is [String: Any]
        else { throw MCPError.invalidResponse }
        try writer.sync { try write(["method": "notifications/initialized"]) }
    }

    func execute(_ name: String?, arguments: Data, id: String, permit: SkydiveInputPermit? = nil) throws -> Data {
        guard let name else {
            let list = try request("tools/list", id: id, params: [:])
            guard let tools = list["tools"] as? [[String: Any]], list["nextCursor"] == nil else {
                throw MCPError.invalidResponse
            }
            return try JSONSerialization.data(withJSONObject: tools)
        }
        guard var args = try? JSONSerialization.jsonObject(with: arguments) as? [String: Any] else {
            throw MCPError.rejected
        }
        if name == "desktop_snapshot", args["include_bounds"] == nil { args["include_bounds"] = true }
        let result = try request("tools/call", id: id, params: ["name": name, "arguments": args], permit: permit)
        return try SkydiveMCPResponse.envelope(result, tool: name, arguments: args)
    }

    private func request(_ method: String, id: String, params: [String: Any], permit: SkydiveInputPermit? = nil) throws
        -> [String: Any]
    {
        try writer.sync {
            guard !closing.withLock({ $0 }) else { throw CancellationError() }
            // Initialization and earlier calls can have outlived the proposal.
            if let permit, !permit.allowsInput { throw SkydiveInputPermit.Withdrawn() }
            try write(["method": method, "id": id, "params": params])
        }
        var buffer = Data()
        let reader = output.fileHandleForReading.fileDescriptor
        var bytes = [UInt8](repeating: 0, count: 32_768)
        while true {
            let count = Darwin.read(reader, &bytes, bytes.count)
            if count < 0, errno == EINTR { continue }
            guard count > 0 else { throw MCPError.unavailable }
            guard buffer.count + count <= 8 * 1024 * 1024 else { throw MCPError.invalidResponse }
            buffer.append(bytes, count: count)
            guard bytes.prefix(count).contains(10) else { continue }
            return try SkydiveMCPResponse.result(buffer, id: id)
        }
    }

    private func write(_ message: [String: Any]) throws {
        var rpc = message
        rpc["jsonrpc"] = "2.0"
        var line = try JSONSerialization.data(withJSONObject: rpc)
        guard line.count <= 4 * 1024 * 1024 else { throw MCPError.rejected }
        line.append(10)
        try input.fileHandleForWriting.write(contentsOf: line)
    }
}

/// No server-provided text is used for errors. It can contain private arguments or screen contents.
enum SkydiveMCPResponse {
    /// Nested identity checks return raw MCP envelopes, not the scoped
    /// observation shown to the model. Report counts without copying labels.
    static func summary(_ output: Data) -> String {
        if output.count <= 65_536,
            let fields = try? JSONSerialization.jsonObject(with: output) as? [String: Any],
            let rows = fields["data"] as? [Any]
        {
            return L10n.text("返回了 \(rows.count) 项。", "Returned \(rows.count) items.")
        }
        return L10n.text("返回了 \(output.count) 字节。", "Returned \(output.count) bytes.")
    }

    /// An inner focus error can describe just the last keystroke of a partially completed operation.
    private static func hasConflictingProgress(_ details: [String: Any]?) -> Bool {
        guard let details else { return false }
        if details["preparatory_scroll"] != nil || details["typing"] != nil || details["after_action"] != nil {
            return true
        }
        if let satisfied = details["postcondition_satisfied"] {
            guard let value = satisfied as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID(), !value.boolValue
            else { return true }
        }
        for key in ["typed_keystrokes", "delivered_chunks", "confirmed_units"] where details[key] != nil {
            guard let number = details[key] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                number == 0
            else { return true }
        }
        return false
    }

    /// On macOS 1.4.1 the two pointer moves count as delivery. The final
    /// hit test runs after those moves and before the first mouse down.
    /// A second down in a multi-click could carry the same error.
    private static func interceptedBeforeClick(
        _ body: [String: Any], failure: [String: Any], details: [String: Any], arguments: [String: Any]
    ) -> Bool {
        guard body["version"] as? String == "2.7", body["command"] as? String == "click", body.count == 4,
            arguments.count == 1, let ref = arguments["ref_id"] as? String, !ref.isEmpty,
            failure["code"] as? String == "ACTION_FAILED",
            failure["message"] as? String == "Physical input point is intercepted by another accessibility element",
            failure.count == 4 || (failure.count == 5 && failure["suggestion"] is String),
            let disposition = failure["disposition"] as? [String: Any], disposition.count == 2,
            disposition["delivery"] as? String == "delivered_unverified", disposition["retry"] as? String == "unsafe",
            details.count == 3, details["occluder_role"] is String || details["occluder_role"] is NSNull,
            details["occluder_name"] is String || details["occluder_name"] is NSNull
        else { return false }
        return true
    }

    static func unconfirmedCode(_ error: any Error) -> String? {
        if let failure = error as? MCPUnconfirmedFailure { return failure.reason.rawValue }
        if error as? MCPError == .timeout { return MCPRefusal.timeout.rawValue }
        return nil
    }

    /// Keep read failures separate from the indeterminate outcome of a write.
    static func readFailure(_ error: any Error) -> String {
        if let refusal = error as? MCPRefusal { return refusal.message }
        if let failure = error as? MCPUnconfirmedFailure { return failure.reason.message }
        if error is CancellationError { return L10n.text("已取消读取", "Read cancelled.") }
        switch error as? MCPError {
        case .timeout: return MCPRefusal.timeout.message
        case .unavailable: return L10n.text("无法连接 agent-desktop", "Couldn’t connect to agent-desktop.")
        case .rejected: return L10n.text("agent-desktop 拒绝了读取请求", "agent-desktop rejected the read request.")
        case .invalidResponse, nil:
            return L10n.text("无法解析 agent-desktop 返回的应用状态", "Couldn’t interpret the app state from agent-desktop.")
        }
    }

    static func canRefineObservation(_ error: any Error) -> Bool {
        (error as? MCPRefusal)?.canReviseProposal(batch: false) == true || error as? MCPError == .timeout
    }

    static func result(_ line: Data, id: String) throws -> [String: Any] {
        guard line.last == 10, let json = try JSONSerialization.jsonObject(with: line) as? [String: Any],
            json["jsonrpc"] as? String == "2.0", json["id"] as? String == id
        else { throw MCPError.invalidResponse }
        guard json["error"] == nil else { throw MCPError.rejected }
        guard let result = json["result"] as? [String: Any] else { throw MCPError.invalidResponse }
        return result
    }

    static func envelope(_ result: [String: Any], tool: String? = nil, arguments: [String: Any] = [:]) throws -> Data {
        if let flag = result["isError"] {
            guard let error = flag as? NSNumber, CFGetTypeID(error) == CFBooleanGetTypeID() else {
                throw MCPError.invalidResponse
            }
            if error.boolValue {
                if let body = result["structuredContent"] as? [String: Any],
                    let ok = body["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), !ok.boolValue,
                    let failure = body["error"] as? [String: Any]
                {
                    if tool == "desktop_type",
                        let typing = MCPTypingFailure(body, failure: failure, arguments: arguments)
                    {
                        throw typing
                    }
                    guard let reason = MCPRefusal(failure: failure) else { throw MCPError.rejected }
                    let disposition = failure["disposition"] as? [String: Any]
                    let details = failure["details"] as? [String: Any]
                    let physical = details?["physical_delivery_started"] as? NSNumber
                    let noInput = physical.map { CFGetTypeID($0) == CFBooleanGetTypeID() && !$0.boolValue } == true
                    let conflictingProgress = hasConflictingProgress(details)
                    guard disposition?["delivery"] as? String == "not_delivered" else {
                        if tool == "desktop_click", reason == .targetOccluded, noInput, let details,
                            interceptedBeforeClick(body, failure: failure, details: details, arguments: arguments)
                        {
                            throw MCPRefusal.targetOccluded
                        }
                        // Raising a window is itself a dispatch. Only the adapter can establish
                        // that the intended physical input did not start.
                        let focusOnly =
                            reason == .timeout && disposition?["delivery"] as? String == "delivered_unverified"
                            && details?["kind"] as? String == "focus_verification" && noInput && !conflictingProgress
                        throw MCPUnconfirmedFailure(reason: reason, focusOnly: focusOnly)
                    }
                    if tool == "desktop_press", reason == .policy, arguments["force"] as? Bool != true,
                        let combo = arguments["combo"] as? String, !combo.isEmpty,
                        failure["message"] as? String
                            == "Key combo '\(combo)' is blocked for safety; pass --force to override",
                        MCPRefusal.isProtectedShortcut(body, failure: failure)
                    {
                        throw MCPRefusal.shortcutBlocked
                    }
                    // A conflicting delivery signal must never re-arm the input.
                    if reason.canReviseProposal(batch: false),
                        conflictingProgress || (details?["physical_delivery_started"] != nil && !noInput)
                            || (disposition?["retry"] != nil && disposition?["retry"] as? String != "safe")
                    {
                        throw MCPUnconfirmedFailure(reason: reason, focusOnly: false)
                    }
                    // Only the complete v2.7 pre-keyboard refusal qualifies. Additional
                    // fields could describe an earlier action or a different failure.
                    if tool == "desktop_press", reason == .actionFailed,
                        body.count == 4, body["version"] as? String == "2.7", body["command"] as? String == "press",
                        failure.count == 4 || (failure.count == 5 && failure["suggestion"] is String),
                        failure["message"] as? String
                            == "Application has no verified focused element for keyboard delivery",
                        details?.count == 2, details?["check"] as? String == "process_focus", noInput,
                        disposition?.count == 2, disposition?["retry"] as? String == "safe"
                    {
                        throw MCPRefusal.processFocus
                    }
                    throw reason
                }
                throw MCPError.rejected
            }
        }
        let body: [String: Any]
        if let structured = result["structuredContent"] {
            guard let object = structured as? [String: Any] else { throw MCPError.invalidResponse }
            body = object
        } else if let parts = result["content"] as? [[String: Any]],
            let text = parts.first(where: { $0["type"] as? String == "text" })?["text"] as? String,
            let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        {
            body = object
        } else {
            throw MCPError.invalidResponse
        }
        guard let ok = body["ok"] as? NSNumber, CFGetTypeID(ok) == CFBooleanGetTypeID(), ok.boolValue,
            let command = body["command"] as? String, !command.isEmpty, body["data"] != nil
        else {
            throw MCPError.invalidResponse
        }
        return try JSONSerialization.data(withJSONObject: body)
    }

}
