import Foundation
import OpenHootComputerUse
import OpenHootConnectorContracts
import OpenHootMCP

/// Supplies OpenHoot Computer Use to local tasks when a device is available.
/// The assistant provides its other tools.
@MainActor
package final class ConnectorLibrary {
    package private(set) var computerUse: LocalToolProvider?
    private var account: ConnectorAccount?
    package var onBindings: ((ConnectorBindings?) -> Void)?

    package init(computerUse device: (any LocalToolDevice)?) {
        guard let device else { return }
        let provider = LocalToolProvider(definition: ComputerUse.definition, device: device) {
            [weak self] in self?.account
        }
        provider.onChange = { [weak self] in self?.publish() }
        computerUse = provider
    }

    package func setAccount(_ next: ConnectorAccount?) {
        guard next != account else { return }
        computerUse?.reset()
        account = next
        onBindings?(nil)
        computerUse?.start()
    }

    private func publish() {
        guard let account, let servers = computerUse?.servers, !servers.isEmpty else {
            onBindings?(nil)
            return
        }
        onBindings?(
            ConnectorBindings(userID: account.userID, grantID: account.grantID, servers: servers))
    }
}

/// The definitions execution reads to classify a task's tools: OpenHoot Computer Use is the only one.
package enum ConnectorRegistry {
    package static let definitions = [ComputerUse.definition]
}
