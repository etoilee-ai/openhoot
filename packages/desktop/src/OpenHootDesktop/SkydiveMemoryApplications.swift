import Foundation
import OpenHootContracts

/// Transient labels for the learning manager. Never add names, locations or
/// versions to the archive or return details for unrelated installations.
package enum SkydiveMemoryApplications {
    package typealias Label = (name: String, build: UInt64, version: String)

    package static func resolve(_ memory: SkydiveMemory) -> [UInt64: Label] {
        resolve(memory, installed: SkydiveApplications.installedURLs)
    }

    static func resolve(_ memory: SkydiveMemory, installed: () -> [URL]) -> [UInt64: Label] {
        var wanted = Set(memory.routes.map(\.surface.app))
        wanted.formUnion((memory.timings ?? []).map(\.transition.surface.app))
        guard !wanted.isEmpty else { return [:] }

        var labels = [UInt64: Label]()
        for url in installed() {
            if Task.isCancelled { return [:] }
            guard url.isFileURL, url.pathExtension.lowercased() == "app",
                let properties = try? url.resourceValues(forKeys: [.isSymbolicLinkKey, .volumeIsLocalKey]),
                properties.isSymbolicLink == false, properties.volumeIsLocal == true,
                let bundle = Bundle(url: url), let identifier = bundle.bundleIdentifier, !identifier.isEmpty
            else { continue }
            let key = memory.digest(identifier)
            guard wanted.contains(key),
                bundle.object(forInfoDictionaryKey: "CFBundlePackageType") as? String == "APPL",
                let version = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String, !version.isEmpty
            else { continue }
            let name =
                bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
                ?? bundle.object(forInfoDictionaryKey: "CFBundleName") as? String
                ?? url.deletingPathExtension().lastPathComponent
            let label: Label = (name, memory.digest(version), version)
            if let previous = labels[key], previous != label {
                // Multiple builds or copies disagree. Leave the archive entry unidentified.
                labels[key] = nil
                wanted.remove(key)
            } else {
                labels[key] = label
            }
        }
        return labels
    }
}
