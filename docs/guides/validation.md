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
| Setup | `bash scripts/lib/swift.sh test --filter 'Onboarding\|HomeSetupTests\|TranscriptionModelSettingsTests'` checks step navigation, practice isolation, model choices and the Home checklist. Set `OPENHOOT_VIEW_PREVIEW_DIR` to a directory under `output/` to inspect offscreen renders. |
| Voice Assistant | `bash scripts/lib/swift.sh test --filter 'OpenHootTaskCaptureTests\|AgentIntentModelTests\|ExecutorSetupTests\|ConnectorExecutionTests\|AsyncTaskExecutorTests'` uses synthetic transcripts and temporary agent executables. It covers dispatch, model choices, Computer Use access, cancellation and follow-ups. |
| Stored work | `bash scripts/lib/swift.sh test --filter 'CoreProblemTests\|StorageRecoveryTests\|ProposedTaskTests\|TaskSessionHandoffTests'` checks historical records, inactive approvals and explicit session actions. |
| Communication | [Build the helper and run the transport check](../contracts/app-helper.md#verification). Confirm that missing models leave capture off and that quitting releases the port. |
| App updates | `bash scripts/lib/swift.sh test --filter AppUpdateTests` checks updater behavior offline. Use two authorized releases on the same channel to verify the prompt, deferral and restart on a Mac. |
| Archive | `OPENHOOT_SIGN_IDENTITY=- pnpm build:desktop` followed by `pnpm check:package` checks a relocated app, its resources, local helper and absence of updater settings. |

## Manual checks

To repeat first launch with fresh Dev settings and macOS permissions, see [Test onboarding from the beginning](../../BUILD.md#test-onboarding-from-the-beginning). This resets every default Dev copy for your account.

### Inspect a Dev copy with the microphone disabled

Build with `OPENHOOT_SIGN_IDENTITY=- bash scripts/build.sh`. The [verification script](../../scripts/verify/openhoot-verify.sh) launches its own copy in `output/verify/` with a temporary data directory, its own helper port and the microphone disabled. The verifier skips automatic model installation and keeps manual download requests separate from other Dev copies. All Dev copies still share macOS permissions and other preferences. Advancing onboarding or changing settings can affect other Dev copies.

```sh
verify=scripts/verify/openhoot-verify.sh
OPENHOOT_VERIFY_ENV="HF_HUB_CACHE=$PWD/output/verify/empty-hub" bash "$verify" launch --menu-only
bash "$verify" doctor
bash "$verify" menu
```

Check the process ID and port against [local diagnostics](../design/desktop/diagnostics.md). The empty cache path keeps this run separate from your Hugging Face cache. Choose **Open main window** from the status menu and go to **Settings → AI models → Dictation**.

1. Choose **English**. Check for **Automatic selection** and a download size. With an empty library, confirm the status reads **Models selected. Download to start dictating.** Model names and both pickers should be hidden.
2. Expand **Advanced…** and compare **Speech model** and **Polish model** with the [recommended pair](usage.md#speech-models). Switch to **Chinese** and confirm both choices change. Open **Show more** and dismiss it. No download should start.
3. In **Polish model**, choose **Show more → Turn off polish**. Check for **Custom**, then click **Restore automatic**. Confirm Chinese stays selected and both models return to automatic selection.
4. Turn polish off again. Switch to English and back to Chinese. Confirm both languages use automatic selection and the previous manual choice stays cleared.

To check the same controls during onboarding, clean up this run and repeat the launch command without `--menu-only`. Click the model button at the top of setup.

```sh
bash "$verify" menu "Quit OpenHoot"
bash "$verify" wait-exit 30
bash "$verify" cleanup
```

Confirm that both processes exit, the port is free, `logs/session.json` is gone and the final app log contains `app.stopped`. To test termination by signal, use `stop` instead of the menu command on a fresh run. `cleanup` removes that run’s copy and retains logs and any snapshots under `output/verify/evidence/`. Keep evidence private. Use `bash "$verify" help` for other commands.

### Test physical input and local inference

Quit the verifier and save any work in the [Dev app](../../BUILD.md#daily-development). On a test Mac with compatible models installed, build while connected so the build can fetch any missing dependencies.

```sh
OPENHOOT_ENV=dev bash scripts/build.sh --stop-running-app
```

Disconnect the network, then run `open -n output/OpenHoot.app`. Grant microphone access. If you skip screen recording, check for a reminder on Home. Check that the speech badge stays ready when polish is unavailable. Under **Settings → AI models → Dictation → Advanced…**, choose a different installed **Speech model** and **Polish model**. Verify dictation in TextEdit with polish on and off. Click **Restore automatic** and check both choices before dictating again. Test system audio separately with permission. Quit, reopen and inspect the saved text. Use a network monitor if the test requires evidence of outbound connection behavior.

Record the app revision, CPU architecture, language, model variant and which checks actually ran. A fixture cannot establish microphone quality, visible window behavior, successful inference on a particular model or Gatekeeper acceptance of a distributed build.

## Public website and releases

Run the [website checks](../../packages/website/README.md#verify-changes) separately. Use `bash scripts/check.sh contracts` for distribution planning and `bash scripts/check.sh release` for offline signing fixtures. Real signing, notarization and publication require release approval. [Distribution guide](release.md)
