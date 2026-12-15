import Foundation
import XCTest

/// Decoded events from a core subscription. Callbacks and assertions may run on different threads.
final class CoreEventLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [[String: Any]] = []

    func append(_ data: Data) {
        guard let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return XCTFail("Expected a JSON object from the core subscription")
        }
        lock.withLock { stored.append(event) }
    }

    var all: [[String: Any]] { lock.withLock { stored } }

    func typed(_ type: String) -> [[String: Any]] {
        all.filter { $0["type"] as? String == type }
    }
}
