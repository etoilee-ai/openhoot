/// The only measurements the app may share. No field accepts a string, identifier or error message.
package enum UsageEvent: Equatable, Sendable {
    package enum DictationOutcome: String, Sendable {
        case inserted, copied, unconfirmed, copyFailed, recognitionFailed, captureFailed, timeout, empty, cancelled
    }
    package enum ImportOutcome: String, Sendable { case success, failed, cancelled }
    package enum TaskOutcome: String, Sendable { case done, failed, cancelled }
    package enum Failure: String, Sendable { case timeout, account, setup, network, storage, agent, other }

    case launch(first: Bool, onboarding: Bool)
    case onboarding(modelReady: Bool)
    case modelImport(polish: Bool, result: ImportOutcome)
    case dictation(DictationOutcome, recognitionMS: Int?, polishMS: Int?, polishFailed: Bool)
    case request(handled: Bool)
    case task(TaskOutcome, failure: Failure?)
    case uncleanExit
    case crash
}

package typealias UsageListener = @MainActor (UsageEvent) -> Void
