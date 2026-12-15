# Public website development

Read the [homepage design](../../docs/design/homepage.md) and [package guide](README.md) before changing the public site. The Mac app builds and runs independently. Keep the website separate from the local helper and desktop data.

- Use the existing OpenHoot design tokens and shared controls. Keep metadata, accessible labels and default UI copy in English. Check localized copy, keyboard navigation, reduced motion and narrow layouts.
- Keep browser code and server logic separate. Keep credentials out of client code. Use sample data only in the demo and never present it as a real result.
- Show errors and give the reader a way to retry a failed download. Never invent a build version, file URL or success state.
- Run the [website checks](README.md#verify-changes) and follow the [repository instructions](../../AGENTS.md) for validation and review.

<!-- BEGIN:nextjs-agent-rules -->

## This is NOT the Next.js you know

This version has breaking changes — APIs, conventions, and file structure may all differ from your training data. Read the relevant guide in `node_modules/next/dist/docs/` (resolved from this file's directory; in monorepos the `next` package may not be visible from the repo root) before writing any code. Heed deprecation notices.

This block is written and re-added by `next dev` — verify at `node_modules/next/dist/server/lib/generate-agent-files.js`. Removing it from a diff only re-creates the uncommitted change; committing it with your work keeps the tree clean.

<!-- END:nextjs-agent-rules -->
