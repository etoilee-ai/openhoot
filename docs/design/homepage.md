# Public website

The [OpenHoot website](https://openhoot.ai) runs independently of the Mac app. See the [Next.js package guide](../../packages/website/README.md) for setup. Its [home demo](../../packages/website/components/home/hero/openhoot-hero.tsx) plays scripted examples with sample data. Label Voice Assistant scenes as simulations in English, Chinese and Japanese. Keep shortcuts and descriptions consistent with the [Mac user guide](../guides/usage.md) and [current limitations](../../README.md#known-limitations).

## Pages

- [Home](../../packages/website/app/page.tsx) presents the demo, language picker and navigation. Use the bundled fonts, honor reduced motion and keep the page usable at narrow widths.
- [Download](../../packages/website/app/download/) looks up the Apple silicon preview using [mac-download.ts](../../packages/website/lib/mac-download.ts). The lookup uses `OPENHOOT_DOWNLOAD_BASE_URL` and a five-second timeout. Show a retry when a valid archive is unavailable. `/download/mac` redirects directly to the validated archive.
- The [privacy notice](../../packages/website/app/privacy/page.tsx) and [terms](../../packages/website/app/terms/page.tsx) share the site navigation.

[Website checks](../../packages/website/README.md#verify-changes) · [Manual installation](../guides/release-install.md)
