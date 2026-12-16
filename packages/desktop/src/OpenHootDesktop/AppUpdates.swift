import Foundation
import Observation
import OpenHootInterface

/// One session for the menu, Settings and the sidebar. Hiding a reminder keeps
/// the staged installation available in Settings and on normal quit.
@MainActor
@Observable
package final class AppUpdates {
    package enum Phase: Equatable {
        case unavailable(AppText)
        case idle
        case checking
        case latest
        case offered(String)
        case downloading(String, Double?)
        case ready(String)
        case restarting
        case failed(AppText)
    }

    package let currentVersion: String
    package private(set) var phase: Phase = .idle
    private var dismissedVersion: String?
    @ObservationIgnored var onCheck: (() -> Void)?
    @ObservationIgnored private var install: (() -> Void)?

    init(currentVersion: String) {
        self.currentVersion = currentVersion
    }

    static func version(_ name: String, build: String) -> String {
        name == build ? name : "\(name) (\(build))"
    }

    package var available: Bool {
        if case .unavailable = phase { return false }
        return true
    }

    package var readyVersion: String? {
        if case .ready(let version) = phase { return version }
        return nil
    }

    package var showCard: Bool {
        guard let readyVersion else { return false }
        return readyVersion != dismissedVersion
    }

    func disable(_ reason: AppText) {
        phase = .unavailable(reason)
        onCheck = nil
    }

    package func check() {
        switch phase {
        case .idle, .latest, .offered, .failed:
            guard let onCheck else { return }
            phase = .checking
            onCheck()
        default: break
        }
    }

    func finishChecking() {
        switch phase {
        case .checking, .failed: phase = .latest
        default: break
        }
    }

    func offer(_ version: String) { phase = .offered(version) }

    func download(_ version: String, progress: Double? = nil) {
        phase = .downloading(version, progress.map { max(0, min($0, 1)) })
    }

    func ready(_ version: String, install: @escaping () -> Void) {
        self.install = install
        phase = .ready(version)
    }

    func fail(_ message: AppText) {
        install = nil
        phase = .failed(message)
    }

    package func dismiss() { dismissedVersion = readyVersion }

    package func restart() {
        guard case .ready = phase, let install else { return }
        self.install = nil
        phase = .restarting
        install()
    }
}
