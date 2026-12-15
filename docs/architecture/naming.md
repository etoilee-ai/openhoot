# Naming and compatibility

Use **OpenHoot** for the product in the app, documentation, developer tools and public website. Use `OpenHoot*` for Swift modules, descriptive type names for Swift files, `@openhoot/` for workspace packages and `OPENHOOT_*` for environment variables.

Ship `OpenHoot.app` in `openhoot-macos-<arch>.zip` and `openhoot-macos-<arch>.dmg`. Use OpenHoot for app labels and executable names. Use `OpenHoot` and `OpenHootCore` for the Swift executable products. Keep installed OpenHoot (`ai.adastralab.openhoot`) separate from OpenHoot Dev (`ai.adastralab.openhoot.dev`). Use `~/.openhoot` for installed data and `~/.openhoot-dev/<hash>` for each development app path. Read only OpenHoot configuration and never migrate another installation’s data automatically.

Keep the default local port `47601` and WebSocket path `/openhoot` stable. The development app can request an available port from macOS. Change both ends of the [protocol](../contracts/app-helper.md) together.

[Development settings](../../BUILD.md#daily-development) · [Workspace](system.md#workspace-layout)
