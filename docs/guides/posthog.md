# OpenHoot statistics and PostHog

## Reporting destination

Use [OpenHoot in PostHog US](https://us.posthog.com/project/740206/activity/live) (project `740206`) for both website and Mac events. Keep preview and stable builds in this same project and distinguish them by release channel. The project ID stays the same when its name changes.

In the [project settings](https://us.posthog.com/project/740206/settings/project), verify the project number and US region. Set the project token as the sensitive Vercel production variable `OPENHOOT_POSTHOG_PROJECT_740206_TOKEN` for the website and redeploy. The [collector](../../packages/website/server/analytics.ts) ignores the earlier unscoped variable. Never put a personal API key in a deployment, browser or Mac app. No account system or analytics database is required.

## Current events

The production website accepts small JSON messages at `https://openhoot.ai/api/analytics`. It validates the event name, random identifier and exact fields, then creates a new event for PostHog US. No client IP address, browser headers, cookies, referrer, full URL or request body is forwarded. The server uses a temporary address hash for rate limiting. The collector requests no person profiles or location enrichment. PostHog timestamps events on receipt and applies the project's retention settings.

Filter by `analytics_schema = openhoot_v1`. Website events use `platform = website`. Mac events use `platform = desktop`, `app_version`, `build_number` and `release_channel` (`preview` or `stable`). Report release channels separately. The website deployment must be production even for Mac previews.

| Event | How to interpret it |
| --- | --- |
| `website_page_viewed` | Home, download, privacy or terms. The random website ID lives in the current document only. |
| `website_download_requested`, `website_download_unavailable` | Automatic or manual archive requests, direct redirects or an unavailable feed. A direct link gets a new random ID. These counts cannot establish completed transfers or installs. |
| `app_launched` | `first` marks the first session observed after opt-in. `setup` distinguishes onboarding from an existing setup. |
| `onboarding_completed`, `model_import_finished` | Ready or deferred setup and the result of a speech or polish model installation started while sharing. No file names, locations or model IDs. |
| `openhoot_input_finished` | One outcome per eligible dictation. `first_delivery` marks the first confirmed insertion or copy since opting in. Compute delivery rate as inserted plus copied divided by non-cancelled attempts. Calculate median and P95 from available `recognition_ms` and `polish_ms` separately. Count `polish_failed` independently. |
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
- [Help improve OpenHoot](usage.md#optional-usage-sharing) is off by default. The app uses a fresh random identifier after each opt-in. Turning it off cancels pending requests and clears that identifier. It does not remove previously received events. Development and ordinary CI builds cannot share. Dictation, polish, the helper, logs and the Home summaries work independently.
- A voice request and its tasks can report only under the consent active when the request began. A standalone retry uses the consent active at dispatch. A pending task can still report its outcome after it leaves the 100 most recent tasks on Home. Turning sharing off discards pending reports.
- The app matches the local exit marker to the session in which sharing was active, including a session in which the user first opted in. The session ID stays on the Mac.
- No audio, text, screenshots, paths, logs or crash details are included. There is no offline upload queue or history import. An installed agent can use its own provider connection for requested tasks. See the [Privacy Policy](https://openhoot.ai/privacy).
- The Mac and website tests share [sample events](../../tests/fixtures/usage-events.json) and intercept outgoing requests. After deployment, use the project's live activity view to verify a normal site visit and voluntary use of a release build. Check the channel and fields, then turn sharing off and verify that another dictation produces no event. Keep credentials and user content out of test reports.

## On this Mac

### Dictation

Open **Home → Dictation statistics**. The app keeps the most recent 100 completed dictations from this launch in memory. It records one outcome per attempt, optional processing times and whether polish needed a fallback. The summary keeps no text, audio, app name, capture ID or timestamp. Quitting clears it. Closing the window leaves OpenHoot running.

An attempt starts when the app asks the helper to begin dictation. Setup, practice, sensitive or unverified starting fields and private clipboard results are excluded. The app counts a delivery for direct insertion, a pasteboard read after **⌘V** with the same verified destination, or a non-private copy. A clipboard manager can also cause a read, so the paste count is an estimate. Divide deliveries by all attempts except cancellations. Unconfirmed pastes, empty results, capture failures, recognition failures and timeouts stay in the denominator. Copying something new after a paste prevents clipboard restoration and does not exclude an otherwise eligible attempt. With no eligible attempts the app leaves the rate blank.

Recognition time adds up calls that process audio and finalize the local stream. It excludes waiting for the next microphone packet. Polish time sums the calls that returned an edit, including an empty edit, into one sample per dictation. A call that throws or skips a paragraph adds no time. If an edit arrives as the polish deadline expires, its time still counts and the original wording stays in place. Discarding the dictation drops all timings. A setup failure still counts as a fallback and preserves the original wording. If no call returned an edit, the dictation contributes no polish timing sample. Each row reports its own sample count, median and P95 in milliseconds. P95 is the smallest measured value that covers at least 95% of samples. Unavailable timings and skipped passes add no samples.

The [local protocol](../contracts/app-helper.md#dictation) carries the timings. Existing word and time totals stay on this Mac across launches. Confirmed, non-private insertions and copies add to those totals. The separate [dictation history and storage settings](usage.md) are unchanged.

<a name="openhoot-tasks"></a>
<a name="voice-tasks"></a>
<a name="voice-assistant"></a>

### Voice Assistant statistics

Open **Home → Voice Assistant statistics** after the first request outcome, task dispatch or Computer Use decision since launch. When a double-tap switches dictation to Voice Assistant, the app discards the provisional dictation attempt. The [local protocol](../contracts/app-helper.md) already supplies request outcomes, dispatch cues and task states. The app keeps three independent windows of up to 100 entries each.

| Section | What the numbers mean |
| --- | --- |
| OpenHoot requests | Each `openhoot.task.ended` message identifies a request whose intent processing finished. Handled includes direct answers, typing requests and commands. No action means nothing was dispatched. An interrupted or failed capture without that message is absent. |
| Task status | A dispatch cue selects a task. The latest state of that local task counts once, even after a retry, a follow-up or archiving. A single request can dispatch multiple tasks. Direct answers, text handoffs and remote records add no execution. Completion divides completed tasks by completed plus failed tasks. Running, waiting, pending replies and cancellations stay visible separately. |
| Tasks with saved sessions | Counts tasks with a saved Codex or Claude Code session, by executor. There can be tasks without a session. This does not identify which agent interpreted the request. |
| Computer Use decisions | Counts explicit approvals and declines once per answered confirmation. Closing a review programmatically adds no decision. Approval alone says nothing about whether the action succeeded. |

The summary holds only request and task identifiers needed to match updates in memory, outcome flags and counts. It never copies the request text, results, session IDs, model prompts, window contents, tool arguments or credentials. Opening history and reconnecting do not create new dispatches. Removing a task removes it from task counts. All three windows clear on quit. The task count from saved history can differ from this launch's statistics.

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
