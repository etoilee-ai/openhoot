# Mac build metadata

Use the build ID to match a local diagnostic record to a particular app or helper build. The version alone can identify several local builds. [Build from source](../../BUILD.md) · [Local diagnostics](../design/desktop/diagnostics.md)

## What the build records

[The build script](../../scripts/lib/build-info.mjs) writes a JSON file. [BuildInfo](../../packages/core/src/OpenHootContracts/BuildInfo.swift) validates its fields when OpenHoot reads it.

| Fields | Meaning |
| --- | --- |
| `schemaVersion`, `buildId`, `builtAt` | Format version `1`, a new UUID for the build and a UTC timestamp with milliseconds. |
| `version`, `buildNumber` | The app version and build number from [Info.plist](../../packages/desktop/app/Resources/Info.plist) or the release build settings. |
| `commitSha`, `dirty` | The full Git revision and whether the working tree contained changes. Missing values are JSON `null`. |
| `buildEnvironment`, `releaseChannel` | Local builds default to `dev` and continuous integration builds to `preview`. Preview releases use `preview` and stable releases use `prod`. Builds outside a release channel have a null channel. |

When Git is unavailable, the build can use a full revision supplied by continuous integration. When both revisions are available they must match. A release requires an identified, clean revision. An explicit `OPENHOOT_ENV` must agree with the release channel.

## Where to look

- A packaged app reads `Contents/Resources/build-info.json`. For a standalone executable, [the Swift wrapper](../../scripts/lib/swift.sh) places `<executable>.build-info.json` beside the binary.
- Check the version in Settings or inspect `runtimeInfo` in the helper’s local `/health` and `/api/trace` responses. The runtime environment defaults to the build environment. An explicit process setting of `OPENHOOT_ENV` can select `dev`, `preview` or `prod`.
- If the file is missing or invalid, the build information is unavailable. Moving the app or starting it again does not change its build ID.
