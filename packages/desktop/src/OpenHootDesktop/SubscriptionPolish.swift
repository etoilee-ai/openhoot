import Foundation
import OpenHootContracts

/// The segmented picker and the advanced model menu use the same routing preference.
package enum PolishPriority: Hashable, Sendable {
    case speed, quality
}

package enum PolishProvider: String, CaseIterable, Sendable {
    case codex, claude

    package var title: String {
        switch self {
        case .codex: "Codex"
        case .claude: "Claude"
        }
    }

    package var agent: ExecutorsSnapshot.ID {
        switch self {
        case .codex: .codex
        case .claude: .claude
        }
    }

    package func connected(to snapshot: ExecutorsSnapshot?) -> Bool {
        guard let entry = snapshot?.executors.first(where: { $0.id == agent }) else { return false }
        return entry.state == .ready || (entry.state == .unchecked && entry.saved && entry.verifiedAt != nil)
    }
}

/// A connection is necessary but not sufficient. Only advertise a fast family
/// actually available via the installed subscription client. No model turn is sent.
@MainActor
package final class SubscriptionPolishCatalog {
    typealias Lookup = @MainActor (PolishProvider) async -> String?
    private let lookup: Lookup
    private var sources: [PolishProvider]?
    private var resolved = [PolishProvider: String]()
    private var pending = [PolishProvider: Task<Void, Never>]()
    private var preference: PolishProvider?
    private var generation = 0
    private var refreshedAt: Date?
    package var changed: (@MainActor ([PolishProvider: String], PolishProvider?) -> Void)?

    package convenience init() {
        self.init { source in
            switch source {
            case .codex: await LunaPolisher.availableModel()
            case .claude: await ClaudePolisher.availableModel()
            }
        }
    }

    init(lookup: @escaping Lookup) { self.lookup = lookup }

    package func update(_ snapshot: ExecutorsSnapshot?, preferred: ExecutorsSnapshot.ID?, force: Bool = false) {
        let candidates = PolishProvider.allCases.filter { $0.connected(to: snapshot) }
        let choice =
            candidates.first { $0.agent == (preferred ?? snapshot?.preferred) }
            ?? candidates.first { $0.agent == snapshot?.preferred } ?? candidates.first
        let previous = preference
        preference = choice
        let now = Date()
        let stale = refreshedAt.map { now.timeIntervalSince($0) >= (resolved.isEmpty ? 60 : 1800) } ?? true
        guard candidates != sources || force || (stale && pending.isEmpty && !candidates.isEmpty) else {
            if previous != choice { publish() }
            return
        }
        generation += 1
        for task in pending.values { task.cancel() }
        pending.removeAll()
        sources = candidates
        refreshedAt = now
        resolved = resolved.filter { candidates.contains($0.key) }
        for source in candidates {
            pending[source] = Task { [weak self, lookup, generation] in
                guard !Task.isCancelled else { return }
                let title = await lookup(source)
                guard let self, !Task.isCancelled, generation == self.generation else { return }
                resolved[source] = title
                pending[source] = nil
                publish()
            }
        }
        publish()
    }

    private func publish() {
        // While checking the preferred provider, keep new dictations local
        // instead of temporarily routing them to a different subscription.
        if let preference, pending[preference] != nil, resolved[preference] == nil {
            changed?([:], preference)
            return
        }
        if pending.isEmpty || !resolved.isEmpty {
            changed?(resolved, resolved.isEmpty ? nil : preference)
        }
    }

    func waitUntilSettled() async {
        for task in pending.values { await task.value }
    }
}

/// A microphone capture freezes its processing choices. A user can revoke
/// permission mid-capture but a later connection cannot opt it in retroactively.
package struct SubscriptionPolishRoute: Equatable, Sendable {
    package let provider: PolishProvider
    package let proofreading: Bool
    package let parallel: Bool
    package let audioPolish: Bool

    init(provider: PolishProvider, proofreading: Bool, parallel: Bool, audioPolish: Bool = false) {
        self.provider = provider
        self.proofreading = proofreading
        self.parallel = proofreading && parallel && provider == .codex
        self.audioPolish = self.parallel && audioPolish
    }

    package init?(
        provider: PolishProvider?, ordinaryMicrophone: Bool,
        audioReview: Bool, parallel: Bool, audioPolish: Bool = false
    ) {
        guard let provider, ordinaryMicrophone else { return nil }
        self.init(provider: provider, proofreading: audioReview, parallel: parallel, audioPolish: audioPolish)
    }
}
