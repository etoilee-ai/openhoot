import Foundation
import OpenHootApplication
import OpenHootConfiguration
import OpenHootConnectorExecution
import OpenHootContracts
import OpenHootDomain
import OpenHootExecution
import OpenHootIntelligence
import OpenHootLocalSpeech
import OpenHootPersistence
import OpenHootPorts
import OpenHootSupport
import OpenHootTelemetry

/// The only production location that chooses concrete service implementations.
@MainActor
package enum CoreAssembly {
    package static func assemble(
        config: Configuration, platform: RuntimePlatform, prewarmDictation: Bool = false,
        openHootTasksEnabled: Bool = false
    ) throws -> (engine: CoreEngine, connectors: MCPExecutionSessions) {
        let runtimeInfo = RuntimeMetadata.info(platform: platform, environment: config.environment)
        let store = SQLiteStore(home: config.home)
        let policy = try ProductPolicy.load()
        // The App passes its session ID so App and core records of one run can be joined.
        let log = RuntimeLog(
            home: config.home, process: .core,
            appSessionID: config.environment["OPENHOOT_APP_SESSION_ID"], runID: RequestTrace.runID,
            limitBytes: RuntimeLog.limitBytes(config.environment))
        let connectors = MCPExecutionSessions()
        let userHome = FileManager.default.homeDirectoryForCurrentUser
        let locator = ExecutorLocator(
            userHome: userHome, basePath: config.environment["PATH"] ?? "",
            applicationDirectories: [
                URL(fileURLWithPath: "/Applications"),
                userHome.appendingPathComponent("Applications"),
            ], readLoginShell: { await LoginShell.read(environment: config.environment) })
        let runner = AgentRunner(
            config: config, policy: policy.execution, connectors: connectors, locator: locator)
        let setup = openHootTasksEnabled ? ExecutorSetup(config: config, runner: runner) : nil
        let intentModels = AgentIntentModels(config: config, runner: runner)
        let detector = TaskDetector(config: config, log: log) {
            guard openHootTasksEnabled else { return nil }
            return try intentModels.selection()
        }
        let heartbeats = CaptureHeartbeats(
            home: config.home, runID: RequestTrace.runID,
            appSessionID: config.environment["OPENHOOT_APP_SESSION_ID"])
        let telemetry = CoreTelemetry(
            log: log, heartbeats: heartbeats, status: { log.status }, flush: { log.flush() })
        let tasks = LocalTaskRepository(home: config.home, store: store)
        runner.onToolCall = { taskID, call in
            do { try tasks.saveCall(call, taskID: taskID) } catch {
                FileHandle.standardError.write(Data("OpenHoot could not save a task tool call.\n".utf8))
            }
        }
        let localContext = LocalCaptureContextRepository(home: config.home)
        let localSpeech = LocalSpeech(home: config.modelHome)
        let engine = try CoreEngine(
            config: config, detector: detector, makeDetector: { detector.sibling() },
            executor: runner,
            streamFactory: { _ in try localSpeech.stream() },
            shutdownModels: {
                await intentModels.shutdown()
                await localSpeech.shutdown()
            },
            cancellationEvidence: CancellationEvidence(
                direct: policy.cancellation.direct, excluded: policy.cancellation.excluded,
                clauseBoundary: policy.cancellation.clauseBoundary, closed: policy.cancellation.closed),
            taskRepository: tasks,
            contextRepository: localContext,
            pageRepository: LocalPageRepository(store: store),
            runtimeInfo: runtimeInfo,
            telemetry: telemetry,
            dictationFactory: { sensitive, systemAudio in
                try localSpeech.dictation(sensitive: sensitive, systemAudio: systemAudio)
            }, openHootTasksEnabled: openHootTasksEnabled, executorSetup: setup, followUpTasks: 10)
        if openHootTasksEnabled {
            engine.prepareIntentModel = intentModels.selectionChanged
            engine.listIntentModels = intentModels.availableModels
            engine.intentModelCatalogUpdate = intentModels.catalogUpdate
            engine.makeReviewTranscriber = { try localSpeech.reviewTranscriber() }
            engine.makeReplyTranscription = { try localSpeech.replyTranscription() }
            engine.openReplyJudge = { try intentModels.replyJudge() }
        }
        engine.prepareDictationModels = { localSpeech.prepareDictation() }
        if prewarmDictation { engine.prepareDictationModels() }
        return (engine, connectors)
    }
}
