---
name: verify-openhoot
description: Verify OpenHoot Dev on macOS through Accessibility. Use for manual checks of onboarding, the application and Window menus, local diagnostics and clean shutdown.
---

# Verify OpenHoot Dev

Follow the [manual checks](../../../docs/guides/validation.md#manual-checks) from the repository root. Build locally and use [openhoot-verify.sh](../../../scripts/verify/openhoot-verify.sh) to drive only its own copy of OpenHoot Dev. Start with `launch --menu-only` for background checks. Plain `launch` brings onboarding forward. Avoid changing shared Dev preferences.

Use sample data. Keep evidence private and clean up the run when finished. Report only the behavior you verified. The verifier disables the microphone. Never use the onboarding reset command as routine verification.
