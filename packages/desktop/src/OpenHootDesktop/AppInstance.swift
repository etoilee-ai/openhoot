import AppKit
import OpenHootConfiguration

/// Own one UI per data directory, independently of its port or the bundle's location.
@MainActor
package final class AppInstance {
    private let lease: RuntimeLease
    private var observer: NSObjectProtocol?

    package static func claim() throws -> AppInstance? {
        // A simultaneous first launch can acquire the lock before publishing its owner metadata.
        let deadline = Date().addingTimeInterval(15)
        while true {
            do { return try AppInstance() } catch RuntimeLease.Failure.busy(let owner) {
                if let owner, !owner.stopping, owner.isRunning,
                    let app = NSRunningApplication(processIdentifier: owner.pid)
                {
                    DistributedNotificationCenter.default().postNotificationName(
                        notification(owner.id), object: nil, deliverImmediately: true)
                    app.activate(options: [.activateAllWindows])
                    return nil
                }
                if Date() >= deadline { throw RuntimeLease.Failure.busy(owner) }
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
    }

    private init() throws { lease = try RuntimeLease(home: OpenHootEnvironment.home(), name: "app") }

    package func beginShutdown() { try? lease.markStopping() }

    package func onReopen(_ action: @escaping @MainActor () -> Void) {
        observer = DistributedNotificationCenter.default().addObserver(
            forName: Self.notification(lease.owner.id), object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { action() } }
    }

    private static func notification(_ id: String) -> Notification.Name {
        Notification.Name("ai.adastralab.openhoot.reopen.\(id)")
    }
}
