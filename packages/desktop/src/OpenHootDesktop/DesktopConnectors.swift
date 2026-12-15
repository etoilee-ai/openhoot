import OpenHootConnectorContracts
import OpenHootConnectors

extension ConnectorLibrary {
    /// OpenHoot Computer Use for the tasks of whoever uses this Mac; `presence` shows the person what it
    /// does.
    package convenience init(presence: ComputerUsePresence? = nil) {
        self.init(computerUse: DesktopComputerUse(presence: presence))
    }

    /// The only owner of this Mac's tools: OpenHoot has no account, so they belong to whoever uses
    /// this Mac.
    package static let localOwner = ConnectorAccount(userID: "local", grantID: "local")

    /// Opens OpenHoot Computer Use once the App has wired where its bindings go.
    package func activate() { setAccount(Self.localOwner) }
}
