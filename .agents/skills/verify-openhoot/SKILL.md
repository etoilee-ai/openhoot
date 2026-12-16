---
name: verify-openhoot
description: Use macOS Accessibility to verify OpenHoot Dev's visible windows, focus, menus, connection to its helper and clean shutdown.
---

# Verify OpenHoot Dev

From the repository root, reuse a current Dev build or run `OPENHOOT_SIGN_IDENTITY=- bash scripts/build.sh`. Run [verifier](../../../scripts/verify/openhoot-verify.sh) commands with `bash scripts/verify/openhoot-verify.sh <command>`. Skip checks already covered by CI.

## Routine checks

1. Run `launch --menu-only`. Confirm the island appears, the main window stays closed and the previous app keeps focus.
2. In `doctor` output, match the app's established connection to this copy's helper port.
3. Use `menu "Open main window"` and confirm the main window appears in front.
4. Use `menu "Quit OpenHoot"`, then `wait-exit 30` for both processes. Confirm the port is free. In the directory returned by `path home`, check that `logs/session.json` is gone and the log in `logs/app/` contains `app.stopped`.

Drive only the verifier copy you launched. Run `cleanup` for that copy even if a check fails. Use sample data, preserve shared Dev preferences, keep evidence private and report only what you observed.

## Add only when affected or requested

- **Onboarding** — Use plain `launch` to inspect the affected setup screen. Never reset onboarding for routine verification.
- **Model settings** — Prefix the launch command with `OPENHOOT_VERIFY_ENV="HF_HUB_CACHE=$PWD/output/verify/empty-hub"`. Inspect only the affected controls in **Settings → AI models → Dictation**. Expand **Advanced…** for the model pickers.
- **Shutdown** — On a fresh run, use `stop` to test how the app handles SIGTERM.
- **Audio or recognition** — The verifier disables the microphone. Quit it first and follow only the relevant [physical input and local inference checks](../../../docs/guides/validation.md#test-physical-input-and-local-inference) on a test Mac. Report these separately.
