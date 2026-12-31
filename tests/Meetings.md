# Meetings checks

From the repository root on macOS, use the existing SwiftPM cache. The offline tests use temporary notes, synthetic audio and simulated agents. They run offscreen without launching OpenHoot or opening audio devices.

```sh
mkdir -p output/tmp output/clang-cache
export TMPDIR="$PWD/output/tmp" CLANG_MODULE_CACHE_PATH="$PWD/output/clang-cache"
OPENHOOT_VIEW_PREVIEW_DIR="$PWD/output/meeting-previews" \
bash scripts/lib/swift.sh test --disable-sandbox --disable-automatic-resolution \
  --filter 'Meeting.*Tests|LocalTranscriptionTests/testMeeting' --skip testRealCodexOptIn
```

In `output/meeting-previews`, compare the hub, Note, folder and summary views at normal and small sizes. Check the dark Note and the floating timer. The tests render popover contents separately and substitute the delete decision.

The `meeting-detected-*@2x.png` previews show the reminder in English and Chinese. Before hovering, check that the agent name and cloud notice fit under **Meeting detected**, even with Claude Code at the minimum single-row width and in the stacked layout. Without an agent, expect **Now**. Check the 28 pt camera badge and the countdown behind **Start Meeting**. The fill should stop before the menu divider.

The button’s tooltip and accessibility hint should ask for consent and repeat any agent and cloud notice. Test the button, Return and Space. Switching agents after the reminder appears must never send text to the new agent automatically. Actual Core Audio attribution, app icons, focus and full-screen placement need a separate manual check.

Compare the English and Chinese `meeting-settings-*@2x.png` and `meeting-end-*@2x.png` previews. Check that **Stopping in** and **Keeps recording** distinguish the timeout actions. The manual silence warning starts at 30 seconds. Verify the two switches separately.

`MeetingEndTests` advances synthetic microphone, playback, transcript and control observations. `MeetingEndWindowTests` uses the actual reminder, Note and end buttons with simulated input. Check that a blocked start keeps its source through retry, closing the Note keeps detection active, and an expired warning drains the tail once before saving. For a separate authorized live check, try leaving Zoom while keeping the app open, quitting Teams, muting, switching devices, reconnecting and ending a browser call. Check that the prompt leaves the calling app focused.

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
