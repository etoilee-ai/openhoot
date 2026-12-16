---
name: verify-openhoot
description: Use macOS Accessibility to verify OpenHoot Dev's visible windows, focus, menus, connection to its helper and clean shutdown.
---

# Verify OpenHoot Dev

From the repository root, use `launch --menu-only` for the [four routine Mac checks](../../../docs/guides/validation.md#inspect-a-dev-copy-with-the-microphone-disabled). Verify launch focus, the helper connection, the Window menu and clean shutdown. Skip checks already covered by CI.

For changes to onboarding, model settings or signal handling, check the [launch and quit options](../../../docs/guides/validation.md#checks-for-specific-changes) before starting. Test only the affected or requested behavior. The verifier disables the microphone. Test and report [physical input and local inference](../../../docs/guides/validation.md#test-physical-input-and-local-inference) separately when relevant.

Drive only the [verifier](../../../scripts/verify/openhoot-verify.sh) copy you launched. Preserve shared Dev preferences and never reset onboarding for routine verification. Check the exit before `cleanup`. Clean up your run even on failure. Use sample data, keep evidence private and report only what you observed.
