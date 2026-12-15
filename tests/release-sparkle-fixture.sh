#!/bin/bash
# Model the shipped framework links and Mach-O headers without invoking SwiftPM or Apple tools.
sparkle_fixture() {
  local framework="$1/Contents/Frameworks/Sparkle.framework" binary
  mkdir -p "$framework/Versions/B/Updater.app/Contents/MacOS"
  ln -s B "$framework/Versions/Current"
  for binary in Sparkle Autoupdate Updater.app; do
    ln -s "Versions/Current/$binary" "$framework/$binary"
  done
  for binary in Sparkle Autoupdate Updater.app/Contents/MacOS/Updater; do
    printf '\317\372\355\376' > "$framework/Versions/B/$binary"
    chmod +x "$framework/Versions/B/$binary"
  done
}
