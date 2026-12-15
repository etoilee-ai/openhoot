import Foundation
import OpenHootConfiguration
import OpenHootContracts
import OpenHootInterface

/// Resolves the Swift sidecar inside the installed App, never a checkout or another backend.
package struct CoreRuntime {
    package let executablePath: String
    package let directory: String
    package let envFile: String

    package init?(bundle: Bundle, environment: [String: String], homeDirectory: URL) {
        guard let executable = bundle.executableURL else { return nil }
        executablePath =
            executable.deletingLastPathComponent().appendingPathComponent("OpenHootCore").path
        directory = executable.deletingLastPathComponent().path
        let home =
            environment["OPENHOOT_HOME"]
            ?? homeDirectory.appendingPathComponent(".openhoot").path
        envFile = URL(fileURLWithPath: home).appendingPathComponent(".env").path
    }
}
