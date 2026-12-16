# Public website

The [OpenHoot website](https://openhoot.ai) runs independently of the Mac app. See the [Next.js package guide](../../packages/website/README.md) for setup. Its [home demo](../../packages/website/components/home/hero/openhoot-hero.tsx) plays scripted examples with sample data. Label Voice Assistant scenes as simulations in English, Chinese and Japanese. Keep shortcuts and descriptions consistent with the [Mac user guide](../guides/usage.md) and [current limitations](../../README.md#known-limitations).

## Pages

- [Home](../../packages/website/app/page.tsx) presents the demo, language picker and navigation. Use the bundled fonts, honor reduced motion and keep the page usable at narrow widths.
- [Download](../../packages/website/app/download/) uses [mac-download.ts](../../packages/website/lib/mac-download.ts) to check the stable Apple silicon DMG on `updates.openhoot.ai` with a five-second timeout. If the installer is unavailable, the page offers a retry and `/download/mac` returns 503. Neither route falls back to a preview. Only the page reads the Sparkle feed for an optional version label.
- The [privacy notice](../../packages/website/app/privacy/page.tsx) and [terms](../../packages/website/app/terms/page.tsx) share the site navigation.

[Website checks](../../packages/website/README.md#verify-changes) · [Manual installation](../guides/release-install.md)
