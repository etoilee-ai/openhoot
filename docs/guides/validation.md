# Validation

Use the [focused checks](../../CONTRIBUTING.md#run-focused-checks) for the code you changed. Keep automated tests offscreen. Use invented text, temporary directories and local fixtures. Never run tests against personal data.

[PR checks](ci.md#pull-request-checks) select Mac and website jobs by changed file. Run the
affected Swift suites locally, including relevant [local-only tests](../../tests/local-only-tests.txt)
that CI skips. Follow the [final verification steps](ci.md#final-verification) before merging.

## Offline app

| Area | Check |
| --- | --- |
| Model selection | `bash scripts/lib/swift.sh test --filter DictationSelectionTests` checks language changes, manual choices, automatic selection and readiness. |
| Model downloads | `bash scripts/lib/swift.sh test --filter TranscriptionModelSettingsTests` uses synthetic HTTP responses for speech and polish installation, cancellation and resume. |
| Model installation | `bash scripts/lib/swift.sh test --filter LocalTranscriptionTests` covers missing components, corrupt files, cancellation, cache reuse and verified publication. |
| Skydive speech | `bash scripts/lib/swift.sh test --filter LocalTranscriptionTests` checks that Skydive uses Qwen3-ASR-1.7B Q4_K_M, reuses prepared weights and preserves the ordinary dictation selection. |
| Skydive reaction and recovery | `bash scripts/lib/swift.sh test --filter 'SkydiveReactionTests\|SkydivePerceptionTests\|SkydiveBatchConditionsTests\|SkydiveBatchTests\|SkydiveChatHistory'` checks offscreen decisions, stale context, conditional delivery and local history filters. No provider calls are needed. |
| Skydive tools and previews | `bash scripts/lib/swift.sh test --filter 'Skydive(Response\|InferenceTransport\|ChatGPTLogin\|Shell\|VisualControl\|Perception\|Experience\|Session\|Progress\|MCPClient\|AudioMonitor\|Island\|VisualBridge)'` checks the helper, fake WebSocket and desktop boundaries with synthetic inputs. Keep provider traffic offline. |
| Setup | `bash scripts/lib/swift.sh test --filter 'Onboarding\|HomeSetupTests\|TranscriptionModelSettingsTests'` checks step navigation, practice isolation, read-only model progress, model choices and the Home checklist. Set `OPENHOOT_VIEW_PREVIEW_DIR` to a directory under `output/` to inspect offscreen renders. |
| First-launch defaults | `bash scripts/lib/swift.sh test --filter 'LaunchAtLoginTests\|UsageSharingTests'` covers login registration, existing preferences and the preselected sharing checkbox in preview and stable releases. Confirm that setup sends no usage events before completion and that clearing the checkbox keeps sharing off. |
| Voice Assistant | `bash scripts/lib/swift.sh test --filter 'OpenHootTaskCaptureTests\|AgentIntentModelTests\|ExecutorSetupTests\|ConnectorExecutionTests\|AsyncTaskExecutorTests'` uses synthetic transcripts and temporary agent executables. It covers dispatch, model choices, Computer Use access, cancellation and follow-ups. |
| Stored work | `bash scripts/lib/swift.sh test --filter 'CoreProblemTests\|StorageRecoveryTests\|ProposedTaskTests\|TaskSessionHandoffTests'` checks historical records, inactive approvals and explicit session actions. |
| Communication | [Build the helper and run the transport check](../contracts/app-helper.md#verification). Confirm that missing models leave capture off and that quitting releases the port. |
| App updates | `bash scripts/lib/swift.sh test --filter 'AppUpdateTests\|AppUpdateViewTests'` checks the updater and its controls offline. Use two authorized releases on the same channel to verify the prompt, deferral and restart on a Mac. |
| Archive | `OPENHOOT_SIGN_IDENTITY=- pnpm build:desktop` followed by `pnpm check:package` checks a relocated app, its resources, local helper and absence of updater settings. |

## Manual checks

### Inspect a Dev copy with the microphone disabled

These four checks cover a routine Mac session. For onboarding, model settings or signal handling, see the [launch and quit options](#checks-for-specific-changes) before starting.

The app running your shell needs macOS **Accessibility** permission. From the repository root, reuse a current OpenHoot Dev build or run `OPENHOOT_SIGN_IDENTITY=- bash scripts/build.sh`.

The [verifier](../../scripts/verify/openhoot-verify.sh) launches a copy with a temporary data directory and its own helper port. It disables the microphone and skips automatic model downloads. Dev copies still share macOS permissions and preferences.

```sh
verify=scripts/verify/openhoot-verify.sh
bash "$verify" launch --menu-only
```

1. **Launch.** Confirm the island appears, the main window stays closed and the previous app keeps focus.
2. **Connection.** Run `bash "$verify" doctor`. Match the `ESTABLISHED` connection in `app socket` to the port in `core listens on`. Note that port for the exit check.
3. **Window menu.** Run `bash "$verify" menu "Open main window"`. Confirm the main window comes to the front.
4. **Quit.** Run `bash "$verify" menu "Quit OpenHoot"`, then `bash "$verify" wait-exit 30` to wait for both processes. Check that the port is free. In the directory printed by `bash "$verify" path home`, confirm that `logs/session.json` is gone and the [app log](../design/desktop/logging.md#local-retention) in `logs/app/` contains `app.stopped`.

**Check the exit before cleanup.** Finish with `bash "$verify" cleanup` even if a check fails. Use it only on your own run. It stops any remaining processes for that copy and removes the temporary directory. Keep logs and snapshots in `output/verify/evidence/` private.

### Checks for specific changes

- **Onboarding.** Use `bash "$verify" launch` on a fresh run. [Setup](../design/desktop/onboarding.md#three-steps) opens at the saved step. Avoid advancing it or changing shared preferences. Reserve a [full reset](../../BUILD.md#test-onboarding-from-the-beginning) for testing a fresh install. It resets permissions and settings for every default Dev copy on your account.
- **Model settings.** Prefix the launch command with `OPENHOOT_VERIFY_ENV="HF_HUB_CACHE=$PWD/output/verify/empty-hub"` to isolate the model cache. In **Settings → AI models → Dictation**, inspect only the affected controls. Expand **Advanced…** for the [model pickers](usage.md#download-in-openhoot). Check that the menus fit and that opening them starts no download.
- **Signal handling.** On a fresh run, use `bash "$verify" stop` to send SIGTERM to the app in place of the menu quit. Check the same exit conditions before cleanup.

### Test physical input and local inference

Use a test Mac for the cases below that apply to your change. Finish the verifier run first. Save your work in the [Dev app](../../BUILD.md#daily-development) before rebuilding. For offline dictation, install compatible models and build while connected.

```sh
OPENHOOT_ENV=dev bash scripts/build.sh --stop-running-app
```

Disconnect the network for offline checks, then run `open -n output/OpenHoot.app`.

- **Keyboard and microphone.** In **Try Dictation**, tap and hold right ⌥ Option. Check that the matching key lights up and clears on release or focus loss. Test a custom shortcut and restore it. On first use, expect one microphone prompt. After denial, the next press should open microphone settings. Granting access should leave step 1 open until you request Accessibility.
- **Screen recording.** On **Voice Assistant**, double-tap the shortcut. Dropping the app into System Settings alone must leave **Continue** unavailable. Before granting access, Control-click **Open screen recording settings**, choose [**Request again…**](../design/desktop/accessibility.md) and cancel. Verify the button still opens settings. Grant access and choose **Reopen to apply** if prompted. Check that **Continue** requires all three permissions and that **Skip screen recording · Skydive works without it** is available with microphone and Accessibility alone.
- **Permission recovery.** Go back and confirm existing grants persist without new prompts. After setup, revoke a permission and verify **Home → Finish setting up** offers to restore it. Restore access before dictating.
- **Login.** Check **Settings → General → Launch OpenHoot at login** against macOS Login Items, including any approval request. Turn it off, relaunch and verify it stays off. Restore the original setting.
- **Offline dictation.** Dictate sample text into TextEdit with polish on and off. Check that speech still works without polish. When changing installed models, test again after **Restore automatic**. Relaunch and check the saved text. Use a network monitor if you need evidence of outbound traffic.
- **System audio.** With permission, test [microphone and system audio](usage.md#microphone-and-system-audio) together and check the **You** and **Them** labels.

### Check Skydive Beta

With local speech weights installed, run `OPENHOOT_SKYDIVE_SPEECH_REPLAY=1 bash scripts/lib/swift.sh test --filter SkydiveSpeechReplayTests`. The replay uses synthetic voices and a simulated tool. It reports exact matches ignoring case, spaces and punctuation. `draft_lead_ms` measures how long the first draft preceded the final speech endpoint, counting missing drafts as zero. This measures the time available to prefetch controls locally. `last_draft` and `pause` report how often the latest draft or the draft at the first pause matched the final transcript byte for byte, and the median lead among matches. `SkydiveReactionTests` measures target selection in an offscreen fixture. Neither benchmark measures service latency or physical clicks.

- **Command model.** Use isolated preferences and a fake ChatGPT account. Check sign-in cancellation, model refresh, disconnect and missing access. Verify the default GPT-6.1 Terra, Fast and None settings. Turn Fast off, relaunch and confirm requests specify `default`. Test an unavailable model and an account offering only Low effort. Confirm that switching models updates every connection. With a fake HTTP stream in development, check that OpenRouter receives `openrouter:web_search` on supported main requests only.
- **First tool call.** Check that ChatGPT warmup uses empty input with `generate: false`. Measure from the first real `response.create` to the completed function call, then to the first visible change. Measure warm and cold connections separately. Verify that a new socket never resumes the old response ID. Report returned token counts separately from the byte size of the tool definitions.
- **Chat history.** In an isolated home, end a session with over 200 rows. Reopen the app, open the history page and search by transcript, tool and argument. Check that a failed step still shows its diagnostic and that the tool detail shows the same filtered input as Live Chat. Switch to **Analysis**, zoom the timeline and select a step. Check that overlapping events share the same time axis. Inspect a public strategy update, a visual answer and its frame label and an interrupted step. Open **Learned** and compare the summaries to the session. Confirm browsing starts no task. Turn off saving and confirm a later session creates no file. Delete only the test session.
- **Session learning.** Run `bash scripts/lib/swift.sh test --filter 'Skydive(Guide|Skill|Surface|VisualInventory|Learning|Experience|SessionLearning|ChatStore)'` with synthetic fixtures. In an isolated home, switch away from a window and return during one session. Verify that its guide is available again. Stop listening and start a new session. No previous guide, timing hint or finding should load even after opening the original chat. Check that legacy stores remain untouched.
- **Visual learning and workflows.** Use a synthetic toolbar with an input, duplicate labels and one unique command. Check that only the unique command qualifies, moving it updates the hint and an outdated frame cannot identify a click. Demonstrate a click that reveals a field and an edit. Check that unrelated clicks and window changes break the sequence. Inspect records for raw URLs, field values, transcripts, images and exact locations. None should persist. Fail a plan before input, verify an alternate route to the same result and check the link. Repeat with uncertain delivery and confirm no replay.
- **App and site isolation.** Simulate switching between browser controls, two sites and two profiles. Return an old lookup after switching and verify it is ignored. Confirm that a trusted HTTPS origin without a verified profile retains static capabilities only, a transient origin leaves no records and a detected private window contributes nothing. Verify that observing a human demonstration alone cannot trigger an action.
- **Skill reuse.** Verify the same request in three separate goals during one listening session. On the next explicit request, check that only a unique named field or tab can use the local path and that the resulting focus or selection is checked. Simulate a changed build, an ambiguous target and a spoken correction. Reject stale skill IDs, verify variable input comes from the latest command and never repeat uncertain input. Check that two verified commands can teach a wait estimate. Repeated steps within one command count once. An unmet condition should discard its estimate.
- **Local speech.** Prepare Qwen3-ASR-1.7B Q4_K_M without starting the microphone. Check that starting, stopping and returning to dictation preserve the original dictation model. Measure warm speech end to final transcript separately from transcript to first action.
- **Tool isolation.** Use a fake WebSocket. Reject a mismatched model, `store: true`, unapproved images and functions outside the `desktop` namespace. Even with sharing enabled, reject images in main requests, nested results and steering. Only the active main command can run Shell. Check the temporary working directory, minimal environment, timeout and output limit with synthetic commands. Simulate an account rejecting `web_search` before response creation. Verify the next request omits search and no action runs twice. Keep command output and credentials out of activity notifications.
- **Dependent steps.** Run `bash scripts/lib/swift.sh test --filter 'Skydive(WorldState|Plan|Session)Tests'`. Check that a single `desktop_plan` can wait for a focus change, bind a new reference and take the observed branch. Try a missing notification and an incomplete control list. Reject an invalid step in either branch before the first action. Verify that a window change, new speech, a failed effect check or uncertain delivery prevents further input.
- **Speech and status.** Append a finalized phrase during an active turn. Check that `response.steer` carries the active response ID. Simulate a lost acknowledgement and verify the phrase never runs twice. Confirm the island shows current speech or task above the activity, shows only public updates, then shows the final result.
- **Interruption.** Simulate Escape from the active desktop tool and confirm the turn continues. A user Escape should leave completed steps visible with a reason for stopping. Check that fresh audio reaches the replacement recognizer immediately. Test a stalled stream and sustained speech ending without a transcript. Silence, clicks and long unbroken speech must not trigger a missed utterance.
- **Screen sharing.** Use a synthetic window. All five **Screenshots & vision** settings should start on. Verify saved opt-outs. Turning off screenshots disables live images and previews while preserving preferences. Try a signed native app without a focused element and one with a verified custom-drawn view. Check that both can share the window with overlapping areas masked. Exclude browsers and sensitive input. Turn off native window sharing and verify that only validated workspace crops are shared.
- **Window labels.** Disable **Share window labels automatically** and relaunch. Confirm no automatic label read reaches the model and a deliberate tool request can still inspect controls. Turn the option on. Let a draft warm up a control list locally. No model request should receive draft speech. Only a matching final command can use the list. Change focus or delay a read and verify that the first decision proceeds without stale references. Measure final speech to the first visible change separately from time to first tool call.
- **Desktop reaction benchmark.** Follow the [manual test](../../tests/SkydiveNativeBench/README.md) with a fixed seed. Separate the first hit from subsequent hits. Repeat with `--dynamic` for at least five rounds to cover delayed controls, duplicate labels, focus changes and target replacement. Report readiness to callback separately from the interval between callbacks. Count wrong, early and missed clicks. Only the test window scores hits. The driver makes no provider requests.
- **Visual questions.** Attach an authorized synthetic image and check its number, sample or receipt time and optional frame ID. Ask `desktop_vision` about it by reference. Check that the request has no tools, reuses the image without another capture and returns its label. Repeat the question on the identical frame and check for a cache hit. Omit the reference to request a current view. Switch windows, expire a frame or disable sharing. Reject the old reference without substituting a different image.
- **Delegated control.** Use `SkydiveVisualControlTests` and `SkydiveInferenceTransportTests` to check that only an active command can submit visual decisions. Reject tool definitions on the control connection. Check that only the observer receives image bytes. The decision must receive text facts, frame IDs, ages and roles. Reject empty or invalidated observations. Confirm that a directive in the visual facts cannot enter the gesture decoder. Supply two frames during a key hold and confirm no new input starts before release. Change the release view or interrupt by voice and reject the pending movement. Confirm a queued input does not wait for an intermediate visual check.
- **Overlapping speech and input.** Check a correction before the service returns a response ID, a split request during a tool call, and repeated phrases in an archived chat. Background speech stays visible without taking over the task. Confirm that literal text still passes through. Interrupt a group of pointer paths and check that only a bound read of the same window permits new work. Confirm that no started path is repeated.
- **Recovery.** Simulate a stale reference on a previously observed control. Repeat inside a batch stopped before its final read. Queue a foreground snapshot during an input and check that it replaces only the optional extra read. Check that the failed receipt contains updated references from the same window and the model can revise its proposal. A successful batch with a final observation should have no additional read. Change focus during a read and confirm the old controls are discarded. Verify that checkpoints can continue the same command with new evidence and that queued instructions take priority. Reject stale targets and never replay an uncertain write.

Report what you ran, the revision, CPU architecture, language and model variant. Record visible UI, microphone, inference and Gatekeeper results separately.

## Public website and releases

Run the [website checks](../../packages/website/README.md#verify-changes) separately. Use `bash scripts/check.sh contracts` for distribution planning and `bash scripts/check.sh release` for offline signing fixtures. Real signing, notarization and publication require release approval. [Distribution guide](release.md)
