import Foundation
import OpenHootPorts
import OpenHootTelemetry

extension TaskRepository {
    /// A screenshot enriches the task. The task can proceed with its text when local storage fails.
    func saveOptionalScreenImage(_ image: Data, taskID: String, revision: Int, log: any RuntimeLogging) -> String? {
        do {
            return try saveScreenImage(image, taskID: taskID, revision: revision)
        } catch {
            let details = TelemetryCode.storageDetails(error)
            var attributes: [String: LogValue] = ["store": .token("context")]
            if let number = details.errno { attributes["errno"] = .int(Int(number)) }
            log.record(
                .storageWriteFailed, code: details.code, context: .init(taskID: taskID, revision: revision),
                attributes)
            return nil
        }
    }
}
