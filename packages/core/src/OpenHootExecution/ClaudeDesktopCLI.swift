import Foundation

/// Claude Desktop maintains its CLI in Application Support, independently of Claude.app itself.
struct ClaudeDesktopCLI: Sendable {
    let root: URL

    init(userHome: URL) {
        root = userHome.appending(path: "Library/Application Support/Claude")
    }

    /// Prefer Desktop's fixed launch slots, then its versioned downloads, newest first within
    /// each group. Read only the two known layouts, never the session or VM directories.
    func paths() -> [String] {
        let slots = children(root.appending(path: "claude-code-fixed"))
        let versions = children(root.appending(path: "claude-code")).flatMap(children)
        return [slots, versions].flatMap { directories in
            directories.compactMap { directory -> (String, String)? in
                let contents = directory.appending(path: "claude.app/Contents")
                let executable = contents.appending(path: "MacOS/claude")
                guard ExecutorLocator.isCommand(executable.path),
                    let data = try? Data(contentsOf: contents.appending(path: "Info.plist")),
                    let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                    info["CFBundleIdentifier"] as? String == "com.anthropic.claude-code",
                    let version = info["CFBundleShortVersionString"] as? String
                else { return nil }
                return (executable.path, version)
            }.sorted { lhs, rhs in
                let order = lhs.1.compare(rhs.1, options: .numeric)
                return order == .orderedSame ? lhs.0 < rhs.0 : order == .orderedDescending
            }.map(\.0)
        }
    }

    private func children(_ directory: URL) -> [URL] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.compactMap { name in
            guard !name.hasPrefix(".") else { return nil }
            let child = directory.appendingPathComponent(name)
            guard let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
                values.isDirectory == true, values.isSymbolicLink == false
            else { return nil }
            return child
        }
    }
}
