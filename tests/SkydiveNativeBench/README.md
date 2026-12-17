# Native desktop reaction benchmark

Run this manual check on a Mac with an existing [OpenHoot development build](../../BUILD.md#mac-app) and Accessibility permission. It brings a synthetic AppKit window to the front and clicks its buttons through OpenHoot’s desktop layer and the bundled agent-desktop MCP server. Leave that window in front. The driver uses no model, screenshots, microphone or network calls.

From the repository root, build the debug modules and the standalone driver. The last command opens the window.

```sh
bash scripts/lib/swift.sh build --build-tests
swift tests/SkydiveNativeBench/Build.swift --driver
output/skydive-native-bench/Driver 10 27183
```

The arguments select the number of rounds and the random seed. Append `--perturb` to withdraw the first observed target and replace it before clicking. Each round uses a fresh Accessibility snapshot. The app measures milliseconds from changing the target to receiving the button callback. The first sample includes the first desktop call. Compare the same seeds and report cold and subsequent samples separately. The summary reports actual hits, misses and latency. It measures the desktop portion only.

### Dynamic controls

Run `output/skydive-native-bench/Driver 9 27183 --dynamic` after the same build. The first target appears immediately. Subsequent rounds cycle through a delayed appearance, two temporarily identical buttons, a temporary change of keyboard focus and removal of the old button object. The seed determines both the positions and the 220–400 ms transition delays. Use at least five rounds for a full cycle.

The driver asks the desktop to wait for a unique control on the original window. It gets a fresh control reference before each click. Only the fixture scores hits. After the initial window setup, the driver does not use the fixture's readiness events to time clicks.

- `ready_to_hit_ms` measures from the unique target appearing to the correct AppKit callback. The summary latency figures use this measure.
- `interval_ms` includes the transition delay between successive correct callbacks. The first round has no preceding hit.
- `wrong` counts incorrect button callbacks, including `early` clicks during transitions. `missed` counts requested rounds without a correct callback, including any remaining when the run stops.
