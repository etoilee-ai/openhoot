# Meetings window checks

From the repository root on macOS, use the existing offline SwiftPM cache. Both modes run XCTest with invented notes and simulated input. Neither starts OpenHoot, its helper, the microphone or system audio. The window placement preference is disabled for these tests.

```sh
mkdir -p output/tmp output/clang-cache
export TMPDIR="$PWD/output/tmp" CLANG_MODULE_CACHE_PATH="$PWD/output/clang-cache"
OPENHOOT_VIEW_PREVIEW_DIR="$PWD/output/meetings" bash scripts/lib/swift.sh test --disable-sandbox --disable-automatic-resolution --filter MeetingWindowTests
```

Compare `output/meetings/hub.png` and `note.png` at 1×. Also inspect `hub-small.png`, `note-dark.png`, `note-small.png` and `pill.png`. Offscreen windows have inactive traffic lights.

To interact with the real Meetings views in a foreground test process, run this separately in a graphical login session.

```sh
OPENHOOT_MEETING_HARNESS=1 bash scripts/lib/swift.sh test --disable-sandbox --disable-automatic-resolution --filter MeetingWindowTests/testInteractiveMeeting
```

1. Click **Start Meeting** or press ⌘N. Move and resize the separate Note. Edit the title and **My thoughts**. Check **Transcript**, ⌘F and **Summary**.
2. Click Back, minimize or close the Note. The timer continues. Return from the pill or hub and confirm that the same note and tab remain. Scroll up while new lines arrive.
3. Click **Stop recording**, reopen the saved row and check the edits. Close both windows to exit. Each run uses a fresh temporary directory.
