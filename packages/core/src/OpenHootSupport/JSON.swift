import Foundation

import struct OpenHootContracts.CoreProblem
import protocol OpenHootContracts.CoreProblemCarrying

package func jsonData(_ value: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
}
package func jsonObject(_ data: Data) throws -> [String: Any] {
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        throw CoreFailure("Expected a JSON object")
    }
    return object
}
package func jsonText(_ value: Any) throws -> String {
    String(decoding: try jsonData(value), as: UTF8.self)
}
package func nowMS() -> Double { Date().timeIntervalSince1970 * 1000 }
package struct CoreFailure: LocalizedError, Sendable, CoreProblemCarrying {
    package let message: String
    package let problem: CoreProblem?
    package init(_ message: String) {
        self.message = message
        self.problem = nil
    }
    package init(_ problem: CoreProblem) {
        self.message = problem.legacyText
        self.problem = problem
    }
    package var errorDescription: String? { message }
}
