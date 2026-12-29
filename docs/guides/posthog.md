# OpenHoot statistics and PostHog

## Reporting destination

Use [OpenHoot in PostHog US](https://us.posthog.com/project/740206/activity/live) (project `740206`) for both website and Mac events. Keep preview and stable builds in this same project and distinguish them by release channel. The project ID stays the same when its name changes.

In the [project settings](https://us.posthog.com/project/740206/settings/project), verify the project number and US region. Set the project token as the sensitive Vercel production variable `OPENHOOT_POSTHOG_PROJECT_740206_TOKEN` for the website and redeploy. The [collector](../../packages/website/server/analytics.ts) ignores the earlier unscoped variable. Never put a personal API key in a deployment, browser or Mac app. No account system or analytics database is required.

## Current events

The production website accepts small JSON messages at `https://openhoot.ai/api/analytics`. It validates the event name, random identifier and exact fields, then creates a new event for PostHog US. No client IP address, browser headers, cookies, referrer, full URL or request body is forwarded. The server uses a temporary address hash for rate limiting. The collector requests no person profiles or location enrichment. PostHog timestamps events on receipt and applies the project's retention settings.

Filter by `analytics_schema = openhoot_v1`. Website events use `platform = website`. Mac events use `platform = desktop`, `app_version`, `build_number` and `release_channel` (`preview` or `stable`). Report release channels separately. The website deployment must be production even for Mac previews.

| Event | How to interpret it |
| --- | --- |
| `website_page_viewed` | Home, assistant, download, privacy or terms. The random website ID lives in the current document only. |
| `website_download_requested`, `website_download_unavailable` | Automatic or manual archive requests, direct redirects or an unavailable feed. A direct link gets a new random ID. These counts cannot establish completed transfers or installs. |
| `app_launched` | `first` marks the first launch event for this installation. Re-enabling sharing keeps the same ID and does not reset this flag. `setup` distinguishes onboarding from an existing setup. |
| `onboarding_completed`, `model_import_finished` | Ready or deferred setup and the result of a speech or polish model installation started while sharing. No file names, locations or model IDs. |
| `openhoot_input_finished` | One outcome per eligible dictation. `first_delivery` marks the [first delivery](#dictation) counted while sharing is enabled for this installation. Compute delivery rate as inserted plus copied divided by non-cancelled attempts. Calculate median and P95 from available `recognition_ms` and `polish_ms` separately. Count `polish_failed` independently. |
| `openhoot_task_used`, `openhoot_task_finished` | Request outcomes and terminal outcomes of dispatched tasks. Divide done by done plus failed for completion. A retry can yield a separate outcome. Filter failures by the fixed `failure` category. No request, task or agent session ID is sent. |
| `app_crash_reported`, `app_unclean_exit_detected` | Delayed crash counts and previous runs with an exit marker. Compare each separately with launches. They can overlap and the reporting build can differ from the crashed build. |

For daily and weekly active installations, count distinct Mac IDs with a delivered dictation or handled request by day and week. For next-day and day-seven retention, use the first observed session as the starting event and the same activity definition as the return event. Include only cohorts old enough to have returned. These figures describe participants, and some events can be lost offline. Website and Mac identifiers are separate.

### Mac reports across the event rename

The updated website collector accepts either name in each row, applies the same field checks and forwards each accepted event once under its current name. Previously stored events keep their original names, so the same Mac build can appear under both names.

For reports spanning the collector deployment, filter by `platform = desktop` and `analytics_schema = openhoot_v1`. Within each release channel, group each pair as one event type before calculating counts, rates or distinct installations.

| Measure | Before deployment | After deployment |
| --- | --- | --- |
| Dictation outcome | `voice_input_finished` | `openhoot_input_finished` |
| Task request | `voice_task_used` | `openhoot_task_used` |
| Task outcome | `voice_task_finished` | `openhoot_task_finished` |

Reports covering only events received after deployment can use the current names alone. Keep the schema filter in place because [archive records](#earlier-versions) can also use `voice_task_used` with `analytics_schema IS NULL`.

## Controls and verification

- Website statistics respect Global Privacy Control and Do Not Track. The site sets no analytics cookies and loads no third-party tracking script.
- [Help improve OpenHoot](usage.md#optional-usage-sharing) is preselected on the last step of first-time setup. The app applies the choice when the user finishes setup or chooses **Set up later**. At first launch, the app creates a random installation ID in local app preferences. Existing installations retain their saved ID. Turning sharing off cancels pending requests and keeps that ID on the Mac. Turning sharing back on reuses the ID, so new events can be linked to earlier ones. This does not remove previously received events or send activity from the disabled period. Development and ordinary CI builds cannot share. Dictation, polish, the helper and logs work independently.
- A voice request and its tasks can report only under the consent active when the request began. A standalone retry uses the consent active at dispatch. Turning sharing off discards pending reports. A separate in-memory counter invalidates callbacks from earlier grants, even when the installation ID stays the same. The app sends only fixed outcome and failure categories. It excludes recordings, spoken words, task instructions, execution details, results, session IDs, screenshots, clipboard contents, file paths and logs.
- The app matches the local exit marker to the session in which sharing was active, including the session in which sharing started. The session ID stays on the Mac.
- No audio, text, screenshots, paths, logs or crash details are included. There is no offline upload queue or history import. An installed agent can use its own provider connection for requested tasks. See the [Privacy Policy](https://openhoot.ai/privacy).
- The Mac and website tests share [sample events](../../tests/fixtures/usage-events.json) and intercept outgoing requests. After deployment, use the project's live activity view to verify a normal site visit and voluntary use of a release build. Check the channel and fields, then turn sharing off and verify that another dictation produces no event. Keep credentials and user content out of test reports.

## How the app measures usage

### Dictation

An attempt starts when the app asks the helper to begin dictation. Setup, practice, sensitive or unverified starting fields and private results are excluded. The app counts a delivery for direct insertion, sending **⌘V** with the clipboard unchanged through the final check, or a non-private copy. The paste count is an estimate. [Checking the inserted text](../design/desktop/accessibility.md#dictation) determines whether to restore the clipboard. It does not change the count. If the clipboard changes between sending the shortcut and the final check, the paste counts as unconfirmed. Divide deliveries by all attempts except cancellations. Unconfirmed pastes, empty results, capture failures, recognition failures and timeouts stay in the denominator.

Recognition time adds up calls that process audio and finalize the local stream. It excludes waiting for the next microphone packet. Polish time sums the calls that returned an edit, including an empty edit, into one sample per dictation. A call that throws or skips a paragraph adds no time. If an edit arrives as the polish deadline expires, its time still counts and the original wording stays in place. Discarding the dictation drops all timings. A setup failure still counts as a fallback and preserves the original wording. If no call returned an edit, the dictation contributes no polish timing sample. P95 is the smallest measured value that covers at least 95% of samples. Unavailable timings and skipped passes add no samples.

The [local protocol](../contracts/app-helper.md#dictation) carries the timings. Word and time totals stay on this Mac across launches, as do the numbers by day, hour and app and the dictionary. Non-private deliveries add to those totals. Usage sharing never includes them. The separate [dictation history and storage settings](usage.md) are unchanged.

### Voice Assistant

When a double-tap switches dictation to Voice Assistant, the app discards the provisional dictation attempt. A request ends when the helper reports whether it handled the request. A direct answer can count as handled without dispatching a task. A request can also dispatch multiple tasks. Opening history and reconnecting do not start new dispatches. The app uses local identifiers to match task outcomes to dispatches while sharing is enabled. It never sends these identifiers. Spoken replies, confirmation decisions and tool arguments stay out of usage events.

## Earlier versions

Earlier Mac releases could send usage events through the website to this project. Stable build 413 used the retired website address by default. Renaming a PostHog project cannot redirect those installations.

The [archive script](../../scripts/posthog/dashboards.mjs) prints dashboard names, chart descriptions and SQL for the old event format. It reads no OpenHoot data, needs no key and makes no network requests.

```sh
node scripts/posthog/dashboards.mjs --channel=stable
node scripts/posthog/dashboards.mjs --channel=preview
```

Each command prints three dashboard templates with four charts each. To inspect retained records, run the queries in the OpenHoot project's SQL editor. Start with **Archive coverage**. It separates anonymous installation IDs prefixed with `mac:` from older formats that could refer to accounts. Only the anonymous installation group contributes to the remaining charts. The stable template selects production desktop events and the preview template selects preview desktop events. The queries cover retained history without a rolling date filter.

- **Product** shows daily dictations delivered and spoken requests submitted, monthly active installations, launches by release and setup activity. Plot daily and monthly counts as lines. A submitted request does not establish that a task finished.
- **Tasks and agents** groups submissions by release (`voice_task_used`), agent readiness and check durations by executor (`executor_check_finished`), and result opens by surface (`result_viewed`). Repeated checks and opens count separately. The retained events cannot establish task completion, actual execution time or Computer Use approvals.
- **Reliability** shows recording duration, speech recovery outcomes, incident counts by release and date coverage. Recording duration includes speaking time. A crash may also cause an unclean exit.

Archive queries exclude current events. The archive cannot establish delivery rate or processing latency for the current app. Empty results can mean that no retained events match a channel or identifier format.
