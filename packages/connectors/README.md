# Local connector libraries

[OpenHootConnectorContracts](src/OpenHootConnectorContracts/) defines shared value types, including records that older workspaces can contain. [OpenHootMCP](src/OpenHootMCP/), [OpenHootComputerUse](src/OpenHootComputerUse/) and [OpenHootConnectors](src/OpenHootConnectors/) provide a local Computer Use endpoint. [OpenHootConnectorExecution](src/OpenHootConnectorExecution/) exposes it to the selected agent through a temporary relay for each eligible task. The desktop handles permissions, the pointer and confirmations. Dictation never uses this connector.

Keep the [manifest](src/OpenHootComputerUse/manifest.json) consistent with [its tests](../../tests/OpenHootAppTests/ConnectorMetadataTests.swift). Platform-specific UI belongs in desktop.

From the repository root, run `pnpm --filter @openhoot/connectors build` and `pnpm --filter @openhoot/connectors check`.

[Architecture](../../docs/architecture/system.md) · [Build](../../BUILD.md)
