import OpenHootConnectorContracts

/// OpenHoot Computer Use: the tools that let a task see and operate the apps on this computer.
/// Built in, so every task on this Mac gets them and the
/// person never connects them.
package enum ComputerUse {
    package static let definition = ConnectorDefinition.embedded(PackageResources.manifest_json)
}
