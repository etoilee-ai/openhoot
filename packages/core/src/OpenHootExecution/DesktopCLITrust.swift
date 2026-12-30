import Darwin
import Foundation
import LightweightCodeRequirements
import OpenHootPorts
import OpenHootSupport
import Synchronization

struct VerifiedCLI: Equatable, Sendable {
    let file: CLIFileIdentity
    struct Signature: Equatable, Sendable {
        let publisher: DesktopCLIPublisher
        let requirement: LaunchCodeRequirement

        /// Construct this proof on the discovery worker. The launcher only checks the file
        /// identity and passes the bound requirement to the OS.
        init(publisher: DesktopCLIPublisher, url: URL) throws {
            self.publisher = publisher
            requirement = try publisher.launchRequirement(for: url)
        }
    }
    let signature: Signature?
}

/// A desktop CLI can be hundreds of MB. Cache successful checks only for an unchanged executable.
package final class DesktopCLITrust: Sendable {
    private let verified = Mutex<[ExecutorID: [String: VerifiedCLI]]>([:])
    private let authorize: @Sendable (ExecutorID, URL, CLIFileIdentity) -> VerifiedCLI?

    package convenience init() {
        self.init { id, url, file in
            let publisher: DesktopCLIPublisher = id == .codex ? .codex : .claude
            guard let signature = try? VerifiedCLI.Signature(publisher: publisher, url: url) else { return nil }
            return VerifiedCLI(file: file, signature: signature)
        }
    }

    init(authorize: @escaping @Sendable (ExecutorID, URL, CLIFileIdentity) -> VerifiedCLI?) {
        self.authorize = authorize
    }

    private func managed(_ url: URL, for id: ExecutorID, claudeRoot: URL) -> Bool {
        switch id {
        case .codex:
            return url.pathComponents.contains {
                $0.caseInsensitiveCompare("ChatGPT.app") == .orderedSame
                    || $0.caseInsensitiveCompare("Codex.app") == .orderedSame
            }
        case .claude:
            if url.path.hasPrefix(claudeRoot.path + "/") { return true }
            // Walk the original ancestors as well as the resolved ones. On a case-insensitive
            // volume the same directory can be spelled differently; on other volumes two
            // spellings may actually name different installations.
            var root = stat()
            guard stat(claudeRoot.path, &root) == 0 else { return false }
            var parent = url.deletingLastPathComponent()
            while parent.path != "/" && !parent.path.isEmpty {
                var entry = stat()
                if stat(parent.path, &entry) == 0, entry.st_dev == root.st_dev, entry.st_ino == root.st_ino {
                    return true
                }
                parent.deleteLastPathComponent()
            }
            return false
        }
    }

    /// Reject an escaping desktop link before it can claim the standalone target during deduplication.
    /// This checks paths only. Signature verification stays lazy.
    func allowsAlias(_ file: URL, to resolved: URL, for id: ExecutorID, claudeRoot: URL) -> Bool {
        file.path == resolved.path || !managed(file, for: id, claudeRoot: claudeRoot)
            || managed(resolved, for: id, claudeRoot: claudeRoot)
    }

    /// Recheck the path before use. Saved paths and PATH aliases into a desktop installation
    /// need the same signature verification as a directly discovered executable.
    func verifiedIdentity(_ path: String, for id: ExecutorID, claudeRoot: URL) -> VerifiedCLI? {
        let file = URL(fileURLWithPath: path)
        let resolved = file.resolvingSymlinksInPath()
        guard allowsAlias(file, to: resolved, for: id, claudeRoot: claudeRoot),
            let identity = CLIFileIdentity(resolved.path)
        else { return nil }
        let result: VerifiedCLI
        if !managed(resolved, for: id, claudeRoot: claudeRoot) {
            result = VerifiedCLI(file: identity, signature: nil)
        } else if let cached = verified.withLock({ $0[id]?[resolved.path] }), cached.file == identity {
            result = cached
        } else {
            guard let accepted = authorize(id, resolved, identity), CLIFileIdentity(resolved.path) == identity else {
                return nil
            }
            verified.withLock { $0[id, default: [:]][resolved.path] = accepted }
            result = accepted
        }
        guard CLIFileIdentity(path) == result.file else { return nil }
        return result
    }
}
