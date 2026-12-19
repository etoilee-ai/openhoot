import AppKit
import OpenHootContracts
import OpenHootInterface

/// Authority stays on the desktop. The helper can only propose these operations for a live turn.
@MainActor
package enum SkydiveDesktop {
    package typealias CurrentTurn = @MainActor () -> Bool
    /// Present only for this call when the app authorized a live workspace read.
    package typealias Workspace = @MainActor (_ evidence: String) -> Void

    /// Read-only overlap for one hold. The owner rechecks its sharing policy
    /// and returns true only when this call's sample has been forwarded.
    package struct Motion {
        let origin: SkydiveLiveObserver.PreviewOrigin
        let onSample: @MainActor (SkydiveActionPreview, Int) async -> Bool

        package init(
            origin: SkydiveLiveObserver.PreviewOrigin,
            onSample: @escaping @MainActor (SkydiveActionPreview, Int) async -> Bool
        ) {
            self.origin = origin
            self.onSample = onSample
        }
    }

    package static func perform(
        _ action: SkydiveAction, server: SkydiveDesktopServer,
        workspace: Workspace? = nil, permit: SkydiveInputPermit? = nil, motion: Motion? = nil, isCurrent: CurrentTurn
    ) async -> SkydiveOutcome {
        let target = action.target
        guard !Task.isCancelled, isCurrent(), !target.isEmpty, !target.utf8.contains(0), target.count <= 4096 else {
            return .blocked(L10n.text("无效请求", "Invalid request."))
        }
        let input = permit ?? server.input
        let writes = !action.isObservation
        if writes {
            guard await input.wait(), isCurrent(), input === server.input,
                action.expectedSurface == nil || action.expectedSurface == server.live.current?.id
            else { return .retryableObservation("Speech or foreground changed. No input dispatched.") }
        }
        if let focus = action.focusID, !(await server.live.matches(focus)) {
            if target == "desktop_snapshot" { return .blocked("Focus changed. Observation skipped.") }
            if target == "desktop_press" {
                return .retryableObservation("Focus changed. No key sent. Inspect the current control.")
            }
            return .blocked(L10n.text("输入位置已变，请重新说要输入的内容", "Focus changed. Please repeat the typing request."))
        }
        return await server.perform(action, workspace: workspace, motion: motion) {
            isCurrent() && (!writes || input === server.input)
        }
    }

    /// AppKit can publish the new frontmost process after MCP has returned. Never repeat the launch.
    static func waitForActivation(_ check: () -> String?, timeout: Duration = .milliseconds(450)) async throws
        -> String?
    {
        let deadline = ContinuousClock.now + timeout
        while true {
            try Task.checkCancellation()
            if let name = check() { return name }
            guard ContinuousClock.now < deadline else { return nil }
            try await Task.sleep(for: .milliseconds(15))
        }
    }
}
