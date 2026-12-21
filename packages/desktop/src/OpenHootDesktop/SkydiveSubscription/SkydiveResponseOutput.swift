import Foundation

/// Some Responses sockets send the output only in output_item.done and
/// leave response.completed.output empty. Keep those items on this socket
/// until the matching terminal event. Unfinished items never become actions.
struct SkydiveResponseOutput {
    private typealias Object = [String: Any]
    private var responseID: String?
    private var items = [Int: Object]()
    private var bytes = 0

    mutating func receive(_ packet: Data) throws -> Data {
        guard let event = try? JSONSerialization.jsonObject(with: packet) as? Object,
            let type = event["type"] as? String
        else { return packet }
        switch type {
        case "response.created":
            guard responseID == nil, let id = (event["response"] as? Object)?["id"] as? String, !id.isEmpty
            else { throw VoiceServiceError.format }
            responseID = id
        case "response.output_item.done":
            guard let responseID else { return packet }
            guard event["response_id"] == nil || event["response_id"] as? String == responseID,
                let index = event["output_index"] as? Int, (0..<1024).contains(index),
                let item = event["item"] as? Object, items[index] == nil,
                packet.count <= 8 * 1024 * 1024 - bytes
            else { throw VoiceServiceError.format }
            items[index] = item
            bytes += packet.count
        case "response.completed":
            defer { self = Self() }
            guard !items.isEmpty else { return packet }
            guard var response = event["response"] as? Object, response["id"] as? String == responseID,
                response["status"] as? String == "completed"
            else { throw VoiceServiceError.format }
            // A provider can also repeat the entire output. Never concatenate
            // the two forms, or a single call could be dispatched twice.
            if let final = response["output"] as? [Object], !final.isEmpty { return packet }
            guard response["output"] == nil || (response["output"] as? [Object])?.isEmpty == true else {
                throw VoiceServiceError.format
            }
            let output = try (0..<items.count).map { index -> Object in
                guard let item = items[index],
                    item["type"] as? String != "function_call" || item["status"] as? String == "completed"
                else { throw VoiceServiceError.format }
                return item
            }
            response["output"] = output
            var complete = event
            complete["response"] = response
            return try JSONSerialization.data(withJSONObject: complete, options: .withoutEscapingSlashes)
        case "response.incomplete", "response.failed", "response.cancelled", "error":
            self = Self()
        default: break
        }
        return packet
    }
}
