#!/bin/bash
# Explicit physical microphone acceptance; never called by offline checks.
# Audio stays in memory and is discarded. No core, network or personal OpenHoot data.
set -euo pipefail
cd "$(dirname "$0")/../.."
case "$#:${1:-}" in 0:|1:--headset|1:--expect-silence|1:--built-in) ;; *) echo "Usage: $0 [--headset|--expect-silence|--built-in]" >&2; exit 2 ;; esac
bash scripts/lib/swift.sh build --product OpenHootMicrophoneSmoke
BIN=$(bash scripts/lib/swift.sh build --show-bin-path)
ROOT="$PWD/output/microphone-check"
APP="$ROOT/OpenHoot Microphone Check.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Frameworks"
cp "$BIN/OpenHootMicrophoneSmoke" "$APP/Contents/MacOS/OpenHootMicrophoneCheck"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>OpenHootMicrophoneCheck</string>
<key>CFBundleIdentifier</key><string>ai.adastralab.openhoot.microphone-check</string>
<key>CFBundleName</key><string>OpenHoot Microphone Check</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>NSMicrophoneUsageDescription</key><string>Verify microphone capture locally. Audio is discarded, never saved or uploaded.</string>
<key>LSUIElement</key><true/>
</dict></plist>
PLIST
install_name_tool -add_rpath '@executable_path/../Frameworks' "$APP/Contents/MacOS/OpenHootMicrophoneCheck"
codesign --force --sign - --entitlements packages/desktop/app/entitlements/app.plist "$APP"
echo 'Allow OpenHoot Microphone Check in the macOS prompt. No audio is saved or uploaded.'
: > "$ROOT/result.log"
: > "$ROOT/error.log"
open -n -W --stdout "$ROOT/result.log" --stderr "$ROOT/error.log" "$APP" --args --capture "$@"
cat "$ROOT/result.log"
# open waits for exit but does not propagate the launched process's exit status.
if ! grep -Fxq 'Microphone check completed.' "$ROOT/result.log"; then
    cat "$ROOT/error.log" >&2
    echo 'Physical microphone check failed or permission was denied.' >&2
    exit 1
fi
