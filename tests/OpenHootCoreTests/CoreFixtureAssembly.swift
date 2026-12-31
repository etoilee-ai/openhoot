import Foundation
import OpenHootApplication
import OpenHootComposition
import OpenHootConfiguration
import OpenHootContracts
import OpenHootDomain
import OpenHootIntelligence
import OpenHootPersistence
import OpenHootPorts
import OpenHootTransport
import XCTest

/// Legacy fixtures inject deterministic behavior through the same production ports.
/// No fake providers or test-mode branches are linked into either executable.
@MainActor
extension CoreEngine {
    func request(method: String, path: String, body: Data) async -> (Int, Data, String) {
        await CoreHTTPRouter(engine: self).request(method: method, path: path, body: body)
    }
    func connect(id: UUID, send: @escaping @Sendable (Data) -> Void) {
        subscribe(id: id) { event in send(try! JSONEncoder().encode(event)) }
    }
    func message(id: UUID, data: Data) {
        if let command = try? JSONDecoder().decode(AppMessage.self, from: data) {
            send(id: id, command: command)
        }
    }
    convenience init(
        config: Configuration,
        detection: (@MainActor ([String]) async throws -> [[String: Any]])? = nil,
        execution: (
            @MainActor (TaskRecord, String, @escaping (String) -> Void) async -> (String, String)
        )? = nil,
        executor: (any TaskExecuting)? = nil,
        executorSetup: (any ExecutorSetting)? = nil,
        streamFactory: (@MainActor () -> any TranscriptionStream)? = nil,
        detector supplied: TaskDetector? = nil,
        taskRepository: (any TaskRepository)? = nil,
        runtimeInfo: RuntimeInfo? = nil,
        onCancel: @escaping (String) -> Void = { _ in },
        telemetry: CoreTelemetry = .disabled,
        dictationFactory: (
            @MainActor (_ sensitive: Bool, _ systemAudio: Bool) throws -> DictationCapture?
        )? = nil,
        polishing: @escaping PolishDictation = { _ in nil },
        followUpTasks: Int = 0,
        shutdownModels: @escaping @MainActor () async -> Void = {}
    ) throws {
        let store = SQLiteStore(home: config.home)
        let localContext = LocalCaptureContextRepository(home: config.home)
        let policy = try ProductPolicy.load()
        let detector = supplied ?? TaskDetector(config: config)
        try self.init(
            config: config,
            detector: FixtureDetector(base: detector, operation: detection),
            makeDetector: {
                FixtureDetector(base: detector.sibling(), operation: detection)
            },
            executor: executor
                ?? FixtureExecutor(operation: execution, onCancel: onCancel),
            streamFactory: { _ in streamFactory?() ?? TestStream() },
            shutdownModels: shutdownModels,
            cancellationEvidence: CancellationEvidence(
                direct: policy.cancellation.direct, excluded: policy.cancellation.excluded,
                clauseBoundary: policy.cancellation.clauseBoundary, closed: policy.cancellation.closed),
            taskRepository: taskRepository
                ?? LocalTaskRepository(home: config.home, store: store),
            contextRepository: localContext,
            pageRepository: LocalPageRepository(store: store),
            runtimeInfo: runtimeInfo,
            telemetry: telemetry,
            dictationFactory: dictationFactory, polishDictation: polishing, executorSetup: executorSetup,
            followUpTasks: followUpTasks)
    }
}

@MainActor
private final class FixtureDetector: TaskDetecting {
    let base: TaskDetector
    let operation: (@MainActor ([String]) async throws -> [[String: Any]])?
    /// As in production, one request is current: a newer request, reset or cancel voids it.
    private var currentRequest: UUID?
    init(base: TaskDetector, operation: (@MainActor ([String]) async throws -> [[String: Any]])?) {
        self.base = base
        self.operation = operation
    }
    var configured: Bool { operation != nil || base.configured }
    func requiresTextResult(for finalSpeech: String) -> Bool { base.requiresTextResult(for: finalSpeech) }
    func canFinishText(_ frame: DetectionFrame) -> Bool { operation == nil && base.canFinishText(frame) }
    var answeredRequestID: UUID? { base.answeredRequestID }
    var events: [[String: Any]] { base.events }
    var onRecovery: @MainActor (CoreProblem?) -> Void {
        get { base.onRecovery }
        set { base.onRecovery = newValue }
    }
    var sleep: @MainActor (Double) async throws -> Void { base.sleep }
    func detect(messages: [DetectionFrame], automaticRecovery: Bool) async throws -> [TaskUpdate] {
        if let operation {
            let request = UUID()
            currentRequest = request
            let updates = try await operation(messages.map(TaskDetector.encodeFrame))
            guard currentRequest == request else { throw CancellationError() }
            return try updates.map(TaskUpdate.init)
        }
        return try await base.detect(messages: messages, automaticRecovery: automaticRecovery)
    }
    func reset() {
        currentRequest = nil
        base.reset()
    }
    func prepare() { base.prepare() }
    func cancelPreparation() { base.cancelPreparation() }
    func cancel(preservingCompleted: Bool) {
        currentRequest = nil
        base.cancel(preservingCompleted: preservingCompleted)
    }
    func routes() -> [String: Any] { base.routes() }
    func spendSnapshot() -> [String: Any] { base.spendSnapshot() }
}

@MainActor
private final class FixtureExecutor: TaskExecuting {
    let onCancel: (String) -> Void
    let operation: (@MainActor (TaskRecord, String, @escaping (String) -> Void) async -> (String, String))?
    init(
        operation: (
            @MainActor (TaskRecord, String, @escaping (String) -> Void) async -> (String, String)
        )?, onCancel: @escaping (String) -> Void
    ) {
        self.onCancel = onCancel
        self.operation = operation
    }
    func run(
        _ task: TaskRecord, transcript: String, mayDefer: Bool, progress: @escaping (TaskProgress) -> Void
    ) async -> ExecutionResult {
        if let operation {
            let (status, text) = await operation(task, transcript) { progress(TaskProgress($0)) }
            return ExecutionResult(status: ExecutionResult.Status(rawValue: status)!, text: text)
        }
        return ExecutionResult(status: .failed, text: "No test executor configured.")
    }
    func cancel(_ id: String) {
        onCancel(id)
    }
    func shutdown() async {}
}

extension TranscriptAssembler {
    mutating func accept(_ values: [[String: Any]]) {
        accept(values.compactMap(fixtureToken))
    }
}

// Share the actual helper location across subprocess tests and alternate scratch paths.
func coreHelperURL() -> URL {
    if let path = ProcessInfo.processInfo.environment["OPENHOOT_TEST_HELPER"] {
        return URL(fileURLWithPath: path)
    }
    return URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("output/swift/debug/OpenHootCore")
}

func fixtureToken(_ value: [String: Any]) -> SpeechToken? {
    guard let text = value["text"] as? String else { return nil }
    return SpeechToken(
        text: text, isFinal: value["is_final"] as? Bool == true,
        speaker: (value["speaker"] as? String).map { "S\($0)" },
        startMS: value["start_ms"] as? Double, endMS: value["end_ms"] as? Double)
}

@MainActor
func until(
    _ message: String = "", timeout: Double = 5, file: StaticString = #filePath, line: UInt = #line,
    _ condition: @MainActor () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
    XCTAssertTrue(condition(), "condition not reached \(message)", file: file, line: line)
}
