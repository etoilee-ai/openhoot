# Security

## Report a vulnerability

Email [contact@openhoot.ai](mailto:contact@openhoot.ai?subject=OpenHoot%20security), the [published maintainer address](packages/website/components/legal/legal-info.ts), with the subject **OpenHoot security**. Please keep vulnerabilities out of public issues, pull requests and discussions.

Include the following details when available.

- The affected OpenHoot version or commit, macOS version and chip. For the website, include the page and browser version.
- The macOS permissions needed to reproduce the problem.
- The smallest set of steps that shows the issue using invented text and disposable files.
- What you expected, what happened and what data or actions may be affected.

Remove names, identifiers, tokens, private URLs and local paths. Never attach a real recording, a task folder, a full diagnostics export, a request log or a copy of `~/.openhoot`. If a short error excerpt helps, review it for private information first.

For an ordinary bug that does not expose sensitive information, use [GitHub Issues](https://github.com/etoilee-ai/openhoot/issues).

## Local data

OpenHoot processes audio and cleans up text on the Mac. Accessibility lets OpenHoot paste the transcript into the focused app. The receiving app, clipboard managers and system backups may store that text. Use a disposable document when testing.

The app and helper communicate over the Mac’s loopback interface. Keep that connection private. Avoid forwarding the port or sharing a diagnostics page.

## Sharing diagnostics

[Request logging](docs/guides/usage.md#request-logging) defaults to off in preview and stable builds and on in development. Logs and saved history can contain sensitive text. Disable new request logs before reproducing a sensitive issue and share only the minimum redacted excerpt needed.
