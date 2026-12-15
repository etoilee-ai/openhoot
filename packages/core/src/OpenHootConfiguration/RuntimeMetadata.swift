import Foundation
import OpenHootContracts

/// Reads the installed artifact only. Moving an App or helper never changes its build identity.
package enum RuntimeMetadata {
    package static let build: BuildInfo? = {
        do {
            return try readBuild(
                executable: Bundle.main.executableURL
                    ?? URL(fileURLWithPath: CommandLine.arguments[0]))
        } catch {
            FileHandle.standardError.write(
                Data("OpenHoot build information is unavailable or invalid.\n".utf8))
            return nil
        }
    }()

    package static func readBuild(executable: URL) throws -> BuildInfo {
        let executable = executable.resolvingSymlinksInPath()
        let folder = executable.deletingLastPathComponent()
        let contents = folder.deletingLastPathComponent()
        let packaged =
            folder.lastPathComponent == "MacOS" && contents.lastPathComponent == "Contents"
            && contents.deletingLastPathComponent().pathExtension == "app"
        let file =
            packaged
            ? contents.appendingPathComponent("Resources/build-info.json")
            : folder.appendingPathComponent("\(executable.lastPathComponent).build-info.json")
        return try JSONDecoder().decode(BuildInfo.self, from: Data(contentsOf: file))
    }

    package static func info(
        platform: RuntimePlatform, build: BuildInfo? = RuntimeMetadata.build,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> RuntimeInfo? {
        guard let build else { return nil }
        let runtimeEnvironment: BuildEnvironment
        if let value = environment["OPENHOOT_ENV"], !value.isEmpty {
            guard let parsed = BuildEnvironment(rawValue: value) else {
                FileHandle.standardError.write(Data("OpenHoot runtime environment is invalid.\n".utf8))
                return nil
            }
            runtimeEnvironment = parsed
        } else {
            runtimeEnvironment = build.buildEnvironment
        }
        #if arch(arm64)
            let arch: RuntimeArchitecture? = .arm64
        #elseif arch(x86_64)
            let arch: RuntimeArchitecture? = .x64
        #else
            let arch: RuntimeArchitecture? = nil
        #endif
        return RuntimeInfo(
            environment: runtimeEnvironment, platform: platform,
            os: .macos, arch: arch, build: build)
    }

    package static func json(_ info: RuntimeInfo?) -> Any {
        guard let info, let data = try? JSONEncoder().encode(info),
            let object = try? JSONSerialization.jsonObject(with: data)
        else { return NSNull() }
        return object
    }
}
