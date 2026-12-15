import Foundation
import OpenHootSupport

extension AgentProcess {
    /// Private CLI control frames may carry credentials. Match the reply before returning other frames to the agent runner.
    func claudeControl(_ request: [String: Any], timeoutSeconds: Double = 30) async throws -> [String: Any] {
        let id = UUID().uuidString
        let (replies, reply) = AsyncStream<Data>.makeStream()
        let previousLine = onLine
        let previousExit = onExit
        onLine = { line in
            let data = Data(line.utf8)
            if let object = try? jsonObject(data), object["type"] as? String == "control_response",
                let response = object["response"] as? [String: Any], response["request_id"] as? String == id
            {
                reply.yield(data)
                reply.finish()
            } else {
                previousLine(line)
            }
        }
        onExit = {
            reply.finish()
            previousExit()
        }
        let timeout = Task {
            do { try await Task.sleep(for: .seconds(timeoutSeconds)) } catch { return }
            reply.finish()
            self.stop()
        }
        defer {
            timeout.cancel()
            onLine = previousLine
            onExit = previousExit
        }
        try await send(["type": "control_request", "request_id": id, "request": request], trace: false)
        for await data in replies {
            let envelope = try jsonObject(data)
            if let response = envelope["response"] as? [String: Any], response["subtype"] as? String == "success" {
                return response["response"] as? [String: Any] ?? [:]
            }
            break
        }
        throw CoreFailure("Claude Code did not accept the control request")
    }
}
