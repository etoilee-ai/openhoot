import Foundation

/// Resolve the OpenHoot data directories and the child process environment.
public enum OpenHootEnvironment {
    public static func home(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        userHome: URL = defaultRoot
    ) -> URL {
        environment["OPENHOOT_HOME"].map { URL(fileURLWithPath: $0) }
            ?? userHome.appendingPathComponent(defaultFolder)
    }

    /// Where downloaded speech models and the choice among them live (`models/transcription`):
    /// `OPENHOOT_MODEL_HOME`, else the data home. Development Apps share one (`DesktopLaunch`), so a
    /// copy at a new path does not download them again.
    package static func modelHome(_ environment: [String: String], home: URL) -> URL {
        environment["OPENHOOT_MODEL_HOME"].map { URL(fileURLWithPath: $0) } ?? home
    }

    /// Without `OPENHOOT_HOME`, installed OpenHoot uses `~/.openhoot` on macOS.
    public static var defaultRoot: URL {
        #if os(macOS)
            FileManager.default.homeDirectoryForCurrentUser
        #else
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        #endif
    }
    package static var defaultFolder: String {
        #if os(macOS)
            ".openhoot"
        #else
            "OpenHoot"
        #endif
    }

    /// Keep provenance when the App exports defaults for its helper. Executors must not mistake
    /// those defaults for user overrides when they launch another development App.
    package static func appEnvironment(
        _ source: [String: String], home: URL, modelHome: URL? = nil, port: Int?
    ) -> [String: String] {
        var result = source
        var resolved = ["HOME": home.path]
        if let modelHome { resolved["MODEL_HOME"] = modelHome.path }
        if let port { resolved["PORT"] = String(port) }
        for (name, value) in resolved {
            let key = "OPENHOOT_\(name)"
            if result[key] == nil { result["OPENHOOT_APP_DEFAULT_\(name)"] = value }
            result[key] = value
        }
        return result
    }

    package static func withoutAppDefaults(_ source: [String: String]) -> [String: String] {
        var result = source
        for name in ["HOME", "MODEL_HOME", "PORT"] {
            let key = "OPENHOOT_\(name)"
            if let value = result.removeValue(forKey: "OPENHOOT_APP_DEFAULT_\(name)"),
                result[key] == value
            {
                result.removeValue(forKey: key)
            }
        }
        return result
    }
}
