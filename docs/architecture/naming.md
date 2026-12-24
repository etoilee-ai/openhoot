# Naming and compatibility

Use **OpenHoot** for the product in the app, documentation, developer tools and public website. Use `OpenHoot*` for Swift modules, descriptive type names for Swift files, `@openhoot/` for workspace packages and `OPENHOOT_*` for environment variables.

Ship `OpenHoot.app` in `openhoot-macos-<arch>.zip` and `openhoot-macos-<arch>.dmg`. Use `OpenHoot` and `OpenHootCore` for the Swift executable products. Keep [bundle identifiers and data directories](../../BUILD.md#daily-development) separate for OpenHoot, OpenHoot Preview and OpenHoot Dev. Read only OpenHoot configuration and never migrate another installation’s data automatically.

Keep the default local port `47601` and WebSocket path `/openhoot` stable. Preview and Dev request an available port from macOS by default. Change both ends of the [protocol](../contracts/app-helper.md) together.

[Development settings](../../BUILD.md#daily-development) · [Workspace](system.md#workspace-layout)
