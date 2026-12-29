# Public website

The [OpenHoot website](https://openhoot.ai) runs independently of the Mac app. See the [Next.js package guide](../../packages/website/README.md) for setup. Its [shared desktop demo](../../packages/website/components/home/hero/openhoot-hero.tsx) plays scripted examples with sample data. Label Voice Assistant scenes as simulations in English, Chinese and Japanese. Keep shortcuts and descriptions consistent with the [Mac user guide](../guides/usage.md) and [current limitations](../../README.md#known-limitations).

## Pages

- [Home](../../packages/website/app/page.tsx) opens with a dictated email reply, compares spoken and locally polished text and shows how to dictate in other apps. The original English headline and subtitle stay on the homepage. The `#how` link opens the desktop demo.
- The [first demo](../../packages/website/components/home/hero/dictation.ts) inserts a draft with “Rekrist”, shows the checking indicator, then corrects the name to “Raycast” in place. Keep the correction visible in the reduced motion view. Scrolling enlarges the desktop while playback continues independently. The email stays in the editor.
- The `#proofreading` [example](../../packages/website/components/home/hero/proofreading.tsx) simulates [cloud proofreading](../guides/usage.md#proofreading) without recording or sending anything. Show the original and replacement together. Rotate through the examples while the card is visible, leaving each correction on screen for 2.5 seconds. Pause when the visitor undoes a correction. Start with a static result for reduced motion. Label the example as a cloud demo and keep setup, data transfer and subscription details in the user guide.
- [Voice Assistant Beta](../../packages/website/app/assistant/page.tsx) simulates a message and calendar task and a video edit. Explain how to connect an agent, follow a task and review access and subscription usage.
- Localize each page as a whole, including desktop windows, sample speech, status text, results and accessible descriptions. Keep the language choice across pages. Use the bundled fonts, honor reduced motion and keep both product links available at narrow widths.
- The footer is the only navigation entry for the [blog](../../packages/website/app/blog/page.tsx). Until there are posts, it links to the proofreading demo and the user guide.
- [Download](../../packages/website/app/download/) uses [mac-download.ts](../../packages/website/lib/mac-download.ts) to check the stable Apple silicon DMG on `updates.openhoot.ai` with a five-second timeout. If the installer is unavailable, the page offers a retry and `/download/mac` returns 503. Neither route falls back to a preview. Only the page reads the Sparkle feed for an optional version label.
- The [privacy notice](../../packages/website/app/privacy/page.tsx) and [terms](../../packages/website/app/terms/page.tsx) share the site navigation.

[Website checks](../../packages/website/README.md#verify-changes) · [Manual installation](../guides/release-install.md)
