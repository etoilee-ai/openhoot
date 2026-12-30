# Meetings window checks

From the repository root on macOS, use the existing offline SwiftPM cache. Both modes run XCTest with invented notes and simulated input. Neither starts OpenHoot, its helper, the microphone or system audio. The window placement preference is disabled for these tests.

```sh
mkdir -p output/tmp output/clang-cache
export TMPDIR="$PWD/output/tmp" CLANG_MODULE_CACHE_PATH="$PWD/output/clang-cache"
OPENHOOT_VIEW_PREVIEW_DIR="$PWD/output/meeting-folders" bash scripts/lib/swift.sh test --disable-sandbox --disable-automatic-resolution --filter 'MeetingWindowTests|MeetingFolder|MeetingLibrary|MeetingDeletion'
```

Compare `output/meeting-folders/hub.png` and `note.png` at 1×. Also inspect `hub-small.png`, `note-dark.png`, `note-small.png` and `pill.png`. Review `summary-live.png`, `summary-unavailable.png`, `summary-ready.png`, `summary-working.png`, `summary-done.png`, `overview-retry.png` and `overview-done.png` for generation with simulated replies. Offscreen windows have inactive traffic lights.

Compare `folders.png`, `folder-open.png`, `inline.png`, `detached.png` and `folder-return.png` in order. Check `inline-small.png` and `detached-dark.png` for layout changes. The tests render the contents of the native popovers separately in `folder-picker.png` and `row-menu.png`. They substitute the delete decision and do not invoke the share sheet or system URL handler.

To interact with the real Meetings views in a foreground test process, run this separately in a graphical login session.

```sh
OPENHOOT_MEETING_HARNESS=1 bash scripts/lib/swift.sh test --disable-sandbox --disable-automatic-resolution --filter MeetingWindowTests/testInteractiveMeeting
```

1. Click **Start Meeting** or press ⌘N. Move and resize the separate Note. Edit the title and **My thoughts**. Check **Transcript**, ⌘F and **Summary**.
2. Click Back, minimize or close the Note. The timer continues. Return from the pill or hub and confirm that the same note and tab remain. Scroll up while new lines arrive.
3. Click **Stop recording**. Open the saved row in the main window and check the edits. Choose **Open note in window** and verify that the same edits and tab remain. Go back and confirm that the list is still visible.
4. Create a folder with **Add to folder**, then open it under **Folders**. Check the folder and note previews, rename the folder and remove the note from it. Delete the folder and check that the note remains under **Past notes**.
5. Choose **… → Delete** on a saved note. Cancel once, then confirm. Close both windows to exit. Each run uses a fresh temporary directory.

## Meeting detection and reminders

Run the following from the repository root to exercise the reminder without starting OpenHoot or accessing any audio devices.

```sh
mkdir -p output/tmp output/clang-cache
export TMPDIR="$PWD/output/tmp" CLANG_MODULE_CACHE_PATH="$PWD/output/clang-cache"
OPENHOOT_VIEW_PREVIEW_DIR="$PWD/output/detection-previews" bash scripts/lib/swift.sh test --disable-sandbox --disable-automatic-resolution --filter 'MeetingDetectionTests|MeetingReminderTests'
```

Inspect `meeting-detected-en@2x.png`, `meeting-detected-zh@2x.png`, `meeting-detected-compact@2x.png` and `meeting-detected-narrow@2x.png`. These render the production card with the fallback badge and the close button visible. The tests use synthetic input owners, press **Start Meeting** through accessibility, exercise the native menu actions offscreen and check **Settings → Capture → Automatically detect any call** in a temporary preferences domain.

Actual Core Audio attribution, app icons, focus and full-screen placement require a separate manual check. Browser input can include voice messages or microphone setup. The reminder cannot distinguish sites or identify individual calls in a shared audio process. Its 20-second countdown only dismisses the invitation.

## Optional real Codex check

This check can spend account credits. Run it separately only if you want to send one invented kite meeting to a signed-in Codex CLI. Use the absolute path to your installed CLI. The example uses the native binary bundled with ChatGPT. For Codex.app, replace `ChatGPT.app` with `Codex.app` if it has the same layout.

```sh
mkdir -p output/tmp output/clang-cache
OPENHOOT_MEETING_SMOKE_ALLOW_PAID=1 \
OPENHOOT_MEETING_SMOKE_CODEX="/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex" \
TMPDIR="$PWD/output/tmp" CLANG_MODULE_CACHE_PATH="$PWD/output/clang-cache" \
bash scripts/lib/swift.sh test --disable-sandbox --disable-automatic-resolution \
  --filter MeetingAgentTests/testRealCodexOptIn
```

Expect one passed test and zero skips. The test uses a temporary OpenHoot home and the CLI’s existing sign-in. It checks that one combined response has a title and that the summary mentions Friday. It exercises the production inference adapter without opening a window, recording audio or reading your saved notes. If the CLI cannot confirm sign-in and an isolated ephemeral thread, generation stops before sending the text.
