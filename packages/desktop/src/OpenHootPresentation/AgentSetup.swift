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

    package enum CaptureReadiness: Equatable {
        case checking, needsSetup, ready
    }

    static func isConnected(_ agent: ExecutorsSnapshot.Executor) -> Bool {
        agent.state == .ready || (agent.state == .unchecked && agent.saved)
    }

    package static func ready(_ snapshot: ExecutorsSnapshot, intent: ExecutorsSnapshot.ID?) -> Bool {
        guard let intent else { return false }
        return [intent, snapshot.preferred].allSatisfy { id in
            guard let agent = snapshot.executors.first(where: { $0.id == id }) else { return false }
            return isConnected(agent)
        }
    }
}

extension ActivityOverlayModel {
    /// A new helper reports its agents after the initial connection and history.
    package func voiceAssistantReadiness(intent: ExecutorsSnapshot.ID?) -> AgentSetup.CaptureReadiness {
        guard let snapshot = currentExecutors else { return .checking }
        if AgentSetup.ready(snapshot, intent: intent) { return .ready }
        let checking = snapshot.executors.contains {
            ($0.id == intent || $0.id == snapshot.preferred) && $0.state == .checking
        }
        return checking ? .checking : .needsSetup
    }
}
