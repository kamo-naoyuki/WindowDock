#!/bin/bash
# Retakes the README screenshots in docs/images, using stand-in applications instead of real windows.
# Usage: docs/capture/capture.sh [output folder]
# Needs macOS 14+, and Accessibility and Screen Recording permission for the terminal. Windows open on the main
# display for about half a minute; don't use the mouse or keyboard meanwhile.
set -euo pipefail
cd "$(dirname "$0")/../.."
DEST="${1:-docs/images}"
mkdir -p "$DEST"

OUT="$PWD/.build/capture-$$"
mkdir -p "$OUT/shots"
PIDS=()
cleanup() {
  [[ ${#PIDS[@]} -eq 0 ]] || kill "${PIDS[@]}" 2>/dev/null || true
  rm -rf "$OUT"
}
trap cleanup EXIT

# Reuse the binaries until a source changes.
BUILT="$PWD/.build/capture"
mkdir -p "$BUILT"
if [[ ! -x "$BUILT/capture" || ! -x "$BUILT/fixture" \
  || -n "$(find Sources docs/capture -name '*.swift' -newer "$BUILT/capture" -print -quit)" ]]; then
  rm -f "$BUILT/capture" "$BUILT/fixture"
  swift build --build-system native --target WindowDockCore
  BIN="$(swift build --build-system native --show-bin-path)"
  SOURCES=()
  for source in Sources/WindowDock/*.swift; do
    [[ "$(basename "$source")" == App.swift ]] || SOURCES+=("$source")
  done
  TARGET="$(uname -m)-apple-macos13.0"
  swiftc -target "$TARGET" -parse-as-library docs/capture/FixtureApp.swift -o "$BUILT/fixture" &
  COMPILE=$!
  swiftc -target "$TARGET" -parse-as-library -module-name CaptureScreenshots -I "$BIN/Modules" -I "$BIN" \
    "${SOURCES[@]}" "$BIN"/WindowDockCore.build/*.o docs/capture/CaptureScreenshots.swift -o "$BUILT/capture"
  wait "$COMPILE"
fi

# open_app <name> <kind> <window title>...
open_app() {
  local name="$1" kind="$2" app="$OUT/$1.app/Contents"
  shift 2
  mkdir -p "$app/MacOS" "$app/Resources"
  cp "$BUILT/fixture" "$app/MacOS/$name"
  mkdir "$OUT/$kind.iconset"
  "$BUILT/fixture" --icon "$kind" "$OUT/$kind.iconset/icon_512x512@2x.png"
  sips -z 128 128 "$OUT/$kind.iconset/icon_512x512@2x.png" --out "$OUT/$kind.iconset/icon_128x128.png" >/dev/null
  iconutil -c icns "$OUT/$kind.iconset" -o "$app/Resources/AppIcon.icns"
  cat > "$app/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.WindowDock.Capture.$kind</string>
<key>CFBundleName</key><string>$name</string>
<key>CFBundleExecutable</key><string>$name</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
  "$app/MacOS/$name" "$kind" "$@" &
  PIDS+=($!)
}
open_app Browser browser "Kyoto travel guide" "Hotel search"
open_app Notes notes "Trip checklist" "Meeting notes"
open_app Slides slides "Trip budget"
open_app Chat chat "Travel group"
open_app Editor editor "Trip.swift"
sleep 3

"$BUILT/capture" "$OUT/shots" "${PIDS[@]}" -applicationLanguage en -AppleLanguages "(en)"
for shot in "$OUT"/shots/*.png; do
  sips --resampleWidth "$(( $(sips -g pixelWidth "$shot" | awk '/pixelWidth/ {print $2}') * 3 / 5 ))" "$shot" >/dev/null
  cp "$shot" "$DEST/"
done
