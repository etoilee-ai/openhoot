# @openhoot/website

The [OpenHoot homepage](../../docs/design/homepage.md) shows offline dictation and local polish on Mac and previews optional [cloud proofreading](../../docs/guides/usage.md#proofreading). The [Voice Assistant page](app/assistant/page.tsx) uses scripted examples of [tasks with Codex or Claude Code](../../docs/guides/usage.md#voice-assistant). The download page and `/download/mac` serve the stable Apple silicon DMG. You can [build and run OpenHoot](../../BUILD.md) without running this Next.js site.

## Local development

Install Node.js 24 and the [workspace version of pnpm](../../package.json). The homepage runs without a Swift toolchain or a Mac. From the repository root, run the following commands.

```sh
pnpm install --frozen-lockfile
pnpm dev:website
```

Open the address printed by Next.js, usually `http://localhost:3000`. For a production build, use `pnpm build:website`. To serve that build locally, use `pnpm --filter @openhoot/website start`.

## Source map

| Location | Responsibility |
| --- | --- |
| [app/page.tsx](app/page.tsx), [app/assistant](app/assistant/), [components/home/hero](components/home/hero/) and [components/site](components/site/) | Product pages, interactive demos, navigation, language control and footer |
| [app/download](app/download/) and [lib/mac-download.ts](lib/mac-download.ts) | Download page and direct download route |
| [app/layout.tsx](app/layout.tsx), [shared artwork](../../assets/brand/svg/) and [lib/site-fonts.ts](lib/site-fonts.ts) | Metadata, document language, brand mark and self-hosted fonts |

At build time, [the brand routes](app/brand/) serve the shared [brand artwork](../../assets/brand/) as static SVGs at `/brand/mark.svg` and `/brand/icon.svg`. The site displays the transparent owl in white against dark backgrounds. The download guide, browser tab and README use the dark tile. Next.js renders the tile into the [Apple touch icon](app/apple-icon.tsx) and [share card](app/opengraph-image.tsx).

## Search and languages

The English product pages use `/` and `/assistant`. [Product routes](lib/product-routes.ts) map the same pages to `/zh` and `/ja` prefixes. Each URL renders its own language before JavaScript runs. The language picker links to the corresponding translation. Shared pages use the referring product language, the saved choice or the browser preference. Product translations count toward the existing home and assistant page totals.

Keep [page metadata](lib/product-metadata.ts), [robots.txt](app/robots.ts) and the [sitemap](app/sitemap.ts) aligned. Only include canonical, indexable pages. The footer links to [Blog](app/blog/page.tsx). Once the first article is live, remove the index page’s `noindex` and add the index and article URLs to the sitemap.

## Statistics

The production site counts page views and download requests. The [collector](server/analytics.ts) also accepts fixed-format events from Mac users with usage sharing enabled. Set the sensitive, production-only variable `OPENHOOT_POSTHOG_PROJECT_740206_TOKEN` to the project token from [OpenHoot on PostHog US](https://us.posthog.com/project/740206/settings/project). Never use a personal API key or a public build variable. Missing configuration stops forwarding. Local and preview deployments skip collection. See [event definitions and checks](../../docs/guides/posthog.md).

A directory link can use the fixed fragment `#ref=directory`. The site removes the fragment and stores a rounded expiry minute in the current tab. Only the first download request within a 30-minute window qualifies. The site clears the value on that request or on the next eligible event after expiry. An idle tab can retain the expired value until the tab session ends. The server counts the landing and first automatic or manual download request in its logs, without an identifier or referring URL. No campaign information goes to PostHog. Unavailable downloads and retries do not count as additional conversions. These totals cannot establish completed downloads, installations or unique people.

## Verify changes

```sh
pnpm --filter @openhoot/website check
pnpm build:website
node --test tests/website/*.test.mjs
```

The first command generates route types and checks TypeScript. The tests start the built site, check public pages and confirm that unsupported routes are absent. Check the affected pages at desktop and narrow widths and review browser errors separately.

## Vercel

Serve [OpenHoot](https://openhoot.ai) at the root domain. Redirect `www.openhoot.ai` to
`openhoot.ai` with HTTP 308, preserving the path and query string.

The website checks the stable DMG at `https://updates.openhoot.ai/macos/arm64/openhoot-macos-arm64.dmg`
with a `HEAD` request. Cloudflare R2 must serve the image directly with the
`application/x-apple-diskimage` media type. Vercel deployments always use the stable host.
Outside Vercel, `OPENHOOT_DOWNLOAD_BASE_URL` accepts a local HTTP origin on `127.0.0.1`
for development. The site ignores remote overrides.

The download page shows the version from the adjacent `appcast.xml` only when the feed's
`Last-Modified` date is at least as recent as the DMG's. Sparkle continues to use the ZIP and
delta files for in-app updates.

Set **Root Directory** to `packages/website`. Include files outside the root directory during the build so Next.js can read [the shared artwork](../../assets/brand/svg/). The [project configuration](vercel.json) specifies the remaining settings.

| Setting | Value |
| --- | --- |
| Framework | `nextjs` |
| Install Command | `pnpm install --frozen-lockfile` |
| Build Command | `pnpm build` |
| Output Directory | `.next` |

Vercel runs the build command in the website directory. The repository root’s `pnpm build` also packages the Mac app. Keep the shared lockfile at the root. Never commit personal environment files, generated output or deployment state.

[Workspace layout](../../docs/architecture/system.md#workspace-layout) · [Known limitations](../../README.md#known-limitations)
