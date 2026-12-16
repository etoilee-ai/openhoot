import CryptoKit
import Foundation
import OpenHootConfiguration
import OpenHootTelemetry

/// Resolve before constructing accounts, logs or the helper. A copied development App gets its own home.
package struct DesktopLaunch {
    @MainActor package private(set) static var devConsole: DevConsole?

    /// LaunchServices detaches the app from its terminal. Only a supervised Dev launch needs
    /// this connection. A launcher that has already gone away must not leave a new app running.
    @MainActor package static func connectDevConsole() throws {
        guard Bundle.main.object(forInfoDictionaryKey: "OpenHootEnvironment") as? String == "development",
            let path = ProcessInfo.processInfo.environment["OPENHOOT_DEV_CONSOLE"]
        else { return }
        devConsole = try DevConsole(path: path)
    }

    package let home: URL
    package let port: Int
    package let attachOnly: Bool
    package let environment: [String: String]

    package init(
        environment: [String: String], development: Bool, appURL: URL,
        userHome: URL = FileManager.default.homeDirectoryForCurrentUser
    ) throws {
        let identity = appURL.resolvingSymlinksInPath().standardizedFileURL.path
        let digest = SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }
            .joined()
        let defaultHome =
            development
            ? userHome.appendingPathComponent(".openhoot-dev/\(digest.prefix(24))")
            : userHome.appendingPathComponent(".openhoot")
        home = environment["OPENHOOT_HOME"].map { URL(fileURLWithPath: $0) } ?? defaultHome
        attachOnly = environment["OPENHOOT_CORE_PORT"] != nil
        let raw =
            environment["OPENHOOT_CORE_PORT"] ?? environment["OPENHOOT_PORT"]
            ?? (development ? "0" : "47601")
        guard let value = Int(raw), (attachOnly ? 1...65535 : 0...65535).contains(value),
            environment["OPENHOOT_HOME"] != ""
        else { throw Failure.invalidConfiguration }
        port = value
        // Every development App at its default home shares the downloaded speech models; an
        // explicit `OPENHOOT_HOME` keeps them in that home, as everything else.
        let sharedModels =
            development && environment["OPENHOOT_HOME"] == nil
            ? environment["OPENHOOT_MODEL_HOME"].map { URL(fileURLWithPath: $0) }
                ?? userHome.appendingPathComponent(".openhoot-dev") : nil
        self.environment = OpenHootEnvironment.appEnvironment(
            environment, home: home, modelHome: sharedModels, port: attachOnly ? nil : port)
    }

    package static func prepareEnvironment(bundle: Bundle = .main) throws {
        let settings = try DesktopLaunch(
            environment: ProcessInfo.processInfo.environment,
            development: bundle.object(forInfoDictionaryKey: "OpenHootEnvironment") as? String
                == "development",
            appURL: bundle.bundleURL)
        for name in ["HOME", "MODEL_HOME", "PORT"] {
            for key in ["OPENHOOT_\(name)", "OPENHOOT_APP_DEFAULT_\(name)"] {
                if let value = settings.environment[key] {
                    setenv(key, value, 1)
                } else {
                    unsetenv(key)
                }
            }
        }
    }

    package enum Failure: LocalizedError {
        case invalidConfiguration
        package var errorDescription: String? {
            "Invalid OPENHOOT_HOME, OPENHOOT_PORT or OPENHOOT_CORE_PORT."
        }
    }
}
