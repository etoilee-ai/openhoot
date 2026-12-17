import Darwin
import Foundation
import LightweightCodeRequirements
import OpenHootPorts
import OpenHootSupport
import Security
import Synchronization

/// A failed probe follows an unchanged file across restarts, but not its replacement after an update.
struct CLIFileIdentity: Equatable, Codable, Sendable {
    let device: dev_t
    let inode: ino_t
    let seconds: time_t
    let nanos: Int

    init?(_ path: String) {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        seconds = info.st_ctimespec.tv_sec
        nanos = info.st_ctimespec.tv_nsec
    }
}

/// Use the same publisher constraints on disk and at the point macOS loads the executable.
enum DesktopCLIPublisher: String, Sendable {
    case codex, claude

    private var identifier: String { self == .codex ? "codex" : "com.anthropic.claude-code" }
    private var team: String { self == .codex ? "2DC432GLL2" : "Q6L2SF6YDW" }

    private func requirement(hash: Data? = nil) throws -> LaunchCodeRequirement {
        try LaunchCodeRequirement.allOf {
            SigningIdentifier(identifier)
            TeamIdentifier(team)
            ValidationCategory(.developerID)
            if let hash { CodeDirectoryHash(hash) }
        }
    }

    /// Full validation happens on the discovery worker or in the standalone Terminal helper.
    private func verifiedHash(_ url: URL) -> Data? {
        guard let code = staticCode(url), let rule = try? OnDiskCodeRequirement(requirement()) else { return nil }
        let result = SecStaticCodeCheckValidityWithOnDiskRequirement(code: code, flags: [], requirement: rule)
        guard result.signatureIsValid, result.requirementMatched else { return nil }
        return signingHash(code)
    }

    /// Independently check the signature metadata before spawning, even on hosts where the OS
    /// does not enforce launch constraints. Bind the OS requirement to the originally verified build.
    func launchRequirement(for url: URL) throws -> LaunchCodeRequirement {
        guard let verifiedHash = verifiedHash(url), let code = staticCode(url), signingHash(code) == verifiedHash else {
            throw CoreFailure("The desktop CLI signature changed before launch")
        }
        return try requirement(hash: verifiedHash)
    }

    private func staticCode(_ url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess else { return nil }
        return code
    }

    private func signingHash(_ code: SecStaticCode) -> Data? {
        var info: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(code, flags, &info) == errSecSuccess,
            let values = info as? [String: Any],
            values[kSecCodeInfoIdentifier as String] as? String == identifier,
            values[kSecCodeInfoTeamIdentifier as String] as? String == team
        else { return nil }
        return values[kSecCodeInfoUnique as String] as? Data
    }
}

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
    func verifiedIdentity(_ path: String, for id: ExecutorID, claudeRoot: URL, requireSignature: Bool = false)
        -> VerifiedCLI?
    {
        let file = URL(fileURLWithPath: path)
        let resolved = file.resolvingSymlinksInPath()
        guard allowsAlias(file, to: resolved, for: id, claudeRoot: claudeRoot),
            let identity = CLIFileIdentity(resolved.path)
        else { return nil }
        let result: VerifiedCLI
        if !requireSignature && !managed(resolved, for: id, claudeRoot: claudeRoot) {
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
