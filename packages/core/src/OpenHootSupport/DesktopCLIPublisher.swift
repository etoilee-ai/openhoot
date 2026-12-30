import Darwin
import Foundation
import LightweightCodeRequirements
import Security

/// A failed probe follows an unchanged file across restarts, but not its replacement after an update.
package struct CLIFileIdentity: Equatable, Codable, Sendable {
    let device: dev_t
    package let inode: ino_t
    let seconds: time_t
    let nanos: Int

    package init?(_ path: String) {
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        device = info.st_dev
        inode = info.st_ino
        seconds = info.st_ctimespec.tv_sec
        nanos = info.st_ctimespec.tv_nsec
    }
}

/// Use the same publisher constraints on disk and at the point macOS loads the executable.
package enum DesktopCLIPublisher: String, Sendable {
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
    package func launchRequirement(for url: URL) throws -> LaunchCodeRequirement {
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
