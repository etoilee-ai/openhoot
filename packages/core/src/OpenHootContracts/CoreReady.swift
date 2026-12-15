import Foundation

/// One newline-delimited stdout frame after a parent-owned helper has bound its listener.
package struct CoreReady: Codable {
    package let kind: String
    package let pid: Int32
    package let port: Int

    package init(pid: Int32, port: Int) {
        kind = "ready"
        self.pid = pid
        self.port = port
    }
}
