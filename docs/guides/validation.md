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
| Setup | `bash scripts/lib/swift.sh test --filter 'Onboarding\|HomeSetupTests\|TranscriptionModelSettingsTests'` checks step navigation, practice isolation, read-only model progress, model choices and the Home checklist. Verify that downloads start for the system language, switch only when **Next** confirms a different language and resume for the confirmed language. Set `OPENHOOT_VIEW_PREVIEW_DIR` to a directory under `output/` to inspect offscreen renders. |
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

- **Onboarding.** Use `bash "$verify" launch` on a fresh run. [Setup](../design/desktop/onboarding.md#four-steps) opens at the saved step. Avoid advancing it or changing shared preferences. Reserve a [full reset](../../BUILD.md#test-onboarding-from-the-beginning) for testing a fresh install. It resets permissions and settings for every default Dev copy on your account.
- **Model settings.** Prefix the launch command with `OPENHOOT_VERIFY_ENV="HF_HUB_CACHE=$PWD/output/verify/empty-hub"` to isolate the model cache. In **Settings → AI models → Dictation**, inspect only the affected controls. Expand **Advanced…** for the [model pickers](usage.md#download-in-openhoot). Check that the menus fit and that opening them starts no download.
- **Signal handling.** On a fresh run, use `bash "$verify" stop` to send SIGTERM to the app in place of the menu quit. Check the same exit conditions before cleanup.

### Test physical input and local inference

Use a test Mac for the cases below that apply to your change. Finish the verifier run first. Save your work in the [Dev app](../../BUILD.md#daily-development) before rebuilding. For offline dictation, install compatible models and build while connected.

```sh
OPENHOOT_ENV=dev bash scripts/build.sh --stop-running-app
```

Disconnect the network for offline checks, then run `open -n output/OpenHoot.app`.

- **Keyboard and microphone.** In **Try Dictation**, tap and hold right ⌥ Option. Check that the matching key lights up and clears on release or focus loss. Test a custom shortcut and restore it. On first use, expect one microphone prompt. After denial, the next press should open microphone settings. Granting access should leave step 2 open until you request Accessibility.
- **Screen recording.** On **Voice Assistant**, double-tap the shortcut. Dropping the app into System Settings alone must leave **Continue** unavailable. Before granting access, Control-click **Open screen recording settings**, choose [**Request again…**](../design/desktop/accessibility.md) and cancel. Verify the button still opens settings. Grant access and choose **Reopen to apply** if prompted. Check that step 3 requires all three permissions before you can continue.
- **Permission recovery.** Go back and confirm existing grants persist without new prompts. After setup, revoke a permission and verify **Home → Finish setting up** offers to restore it. Restore access before dictating.
- **Login.** Check **Settings → General → Launch OpenHoot at login** against macOS Login Items, including any approval request. Turn it off, relaunch and verify it stays off. Restore the original setting.
- **Offline dictation.** Dictate sample text into TextEdit with polish on and off. Check that speech still works without polish. When changing installed models, test again after **Restore automatic**. Relaunch and check the saved text. Use a network monitor if you need evidence of outbound traffic.
- **Dictation paste.** Copy a sample phrase. Select a word in a disposable TextEdit document, dictate a replacement and verify that it appears once. Press **⌘V** in a second document and check that the original sample phrase returns. Repeat in a browser and an Electron editor. If the editor does not expose the inserted text, expect the dictation to stay on the clipboard. Check that a newer copy made during delivery survives.
- **Voice Assistant input.** With a connected agent, select sample text in an editable browser field. Double-tap the shortcut and ask for an English translation. Check for one replacement. Repeat in a native field and an Electron editor. Switch to another field before the result arrives and verify that neither field changes. In an editor that blocks paste, expect one attempt, a warning and the result on the clipboard. These requests can use subscription credits.
- **Browser fields.** On a local test page, dictate with a read-only text field focused. Repeat with only the page focused. Expect **Copied to clipboard** without a paste event in both cases. Dictate into an empty editor that cancels paste events. Check that it receives one paste event and stays empty. Verify that you can still paste the dictation into TextEdit.
- **Focus and privacy.** Start dictation in TextEdit, switch to another test app before finishing and check that the new field receives the words. In a test password field, dictate invented text and verify that it stays on the clipboard and out of **History** even if the editor accepts the paste.
- **System audio.** With permission, test [microphone and system audio](usage.md#microphone-and-system-audio) together and check the **You** and **Them** labels.

Report what you ran, the revision, CPU architecture, language and model variant. Record visible UI, microphone, inference and Gatekeeper results separately.

## Public website and releases

Run the [website checks](../../packages/website/README.md#verify-changes) separately. Use `bash scripts/check.sh contracts` for distribution planning and `bash scripts/check.sh release` for offline signing fixtures. Real signing, notarization and publication require release approval. [Distribution guide](release.md)
