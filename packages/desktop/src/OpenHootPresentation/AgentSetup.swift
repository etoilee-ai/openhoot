import OpenHootContracts

/// Both roles must be available. A previously configured CLI can be used immediately after relaunch.
package enum AgentSetup {
    package static func name(_ id: ExecutorsSnapshot.ID) -> String {
        id == .codex ? "Codex" : "Claude Code"
    }

    /// Only probe a fresh helper. Rechecking an agent in use would interrupt its sign-in.
    package static func needsCheck(_ snapshot: ExecutorsSnapshot?) -> Bool {
        guard let snapshot, !snapshot.executors.isEmpty else { return false }
        return snapshot.executors.allSatisfy { $0.state == .unchecked || ($0.state == .missing && $0.saved) }
    }

    package static func ready(_ snapshot: ExecutorsSnapshot, intent: ExecutorsSnapshot.ID?) -> Bool {
        guard let intent else { return false }
        return [intent, snapshot.preferred].allSatisfy { id in
            guard let agent = snapshot.executors.first(where: { $0.id == id }) else { return false }
            return agent.state == .ready || (agent.state == .unchecked && agent.saved)
        }
    }
}
