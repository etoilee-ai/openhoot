import Foundation
import LightweightCodeRequirements
import OpenHootSupport
import Synchronization

/// Reuse only the proof for an unchanged executable. Each launch still
/// enforces the verified publisher and exact code directory hash in macOS.
/// Never retain a CLI process, login, conversation or prompt in the cache.
final class SubscriptionCLI: Sendable {
    static let codex = SubscriptionCLI(publisher: .codex)
    static let claude = SubscriptionCLI(publisher: .claude)

    private struct Entry {
        let url: URL
        let file: CLIFileIdentity
        let requirement: LaunchCodeRequirement
    }

    private let cached = Mutex<Entry?>(nil)
    private let publisher: DesktopCLIPublisher

    private init(publisher: DesktopCLIPublisher) {
        self.publisher = publisher
    }

    // Only called on the existing pipe workers. Concurrent reviewers share
    // one disk scan even if they are launched for the same first recording.
    func verifiedRequirement(for file: URL) -> LaunchCodeRequirement? {
        cached.withLock { cache in
            guard FileManager.default.isExecutableFile(atPath: file.path),
                let identity = CLIFileIdentity(file.path)
            else { return nil }
            if let hit = cache, hit.url == file, hit.file == identity { return hit.requirement }
            guard let verified = try? publisher.launchRequirement(for: file),
                CLIFileIdentity(file.path) == identity
            else { return nil }
            cache = Entry(url: file, file: identity, requirement: verified)
            return verified
        }
    }
}
