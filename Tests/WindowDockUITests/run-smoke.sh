#!/bin/bash
# Builds and runs the AppKit smoke harnesses against real windows (not SwiftPM targets).
# Usage: Tests/WindowDockUITests/run-smoke.sh [--restore-only | --finder-scan-only | --new-window-only | --dock-menu-only | --new-tab-only | --tab-layout-only | --hover-help-only | --tab-move-only | --window-drop-only | --activation-only | --shortcut-only | --nested-split-only | --focus-sync-only | --window-refit-only | --window-follow-only | --workspace-resize-sync-only | --constraint-notice-only | --empty-workspace-only | --auto-group-only | --pane-group-only | --previous-used-tab-only | --tab-search-only | --tab-wheel-only | --tab-preview-only | --tab-preview-hover-only | --tab-preview-capture-only | --default-tab-position-only | --snap-only | --language-settings-only | --pane-divider-width-only | --pane-ratio-only | --release-notes-only | --tab-bar-reveal-delay-only | --vertical-tab-width-only | --stage-manager-only | --space-transfer-only | --spring-load-only | --mouse-gesture-only | --unresponsive-app-only]
# --stage-manager-only turns Stage Manager on while it runs, which rearranges the desktop, so a full run skips it.
# --dock-menu-only briefly shows Finder's real Dock menu and opens and closes a Finder window, so a full run skips it.
# --spaces-only checks Space membership, cross-Space follow/refit suppression, tab indicators and the workspaces that share
# a workspace's tabs on other desktops. It also places a helper window on another desktop (without showing that desktop)
# to check scanning, so it needs a second desktop.
# --space-cycle-only switches to a helper window on a second desktop and back with next/previous tab.
# --space-transfer-only carries a window to the next desktop with Control-Arrow keys and the real pointer, so a full run skips it.
# --spring-load-only drags a temporary file over a tab with the real pointer, so a full run skips that drag.
# --mouse-gesture-only right-clicks and right-drags with the real pointer over windows it opens, so a full run skips it.
# --tab-preview-capture-only captures real windows for tab hover previews after a resize, after opening a window and
# from an app's expanded tabs, so it needs Screen Recording permission; its tab pointer input is injected.
# --tab-title-only checks title fades, adaptive same-app prefixes, hover/active close buttons, stable tab slots, icons
# underlaid beneath or hidden from names, and per-app tab colors (from icons or a palette). It also opens an app's
# window chooser beneath a helper process's window to check that the chooser comes in front.
# --tab-order-only checks optional same-app adjacency after reordering, additions, transfers and grouping.
set -euo pipefail
cd "$(dirname "$0")/../.."

swift build --build-system native --target WindowDockCore
BIN="$(swift build --build-system native --show-bin-path)"
OUT=".build/ui-smoke-$$"
mkdir "$OUT"
trap 'rm -rf "$OUT"' EXIT

APP_SOURCES=()
for source in Sources/WindowDock/*.swift; do
  [[ "$(basename "$source")" == App.swift ]] || APP_SOURCES+=("$source")
done

build() {
  swiftc -target "$(uname -m)-apple-macos13.0" -parse-as-library -module-name WindowDockSmoke -I "$BIN/Modules" -I "$BIN" \
    "${APP_SOURCES[@]}" "$BIN"/WindowDockCore.build/*.o "$@"
}

if [[ "${1:-}" == --snap-only ]]; then
  build Tests/WindowDockUITests/WorkspaceSnapSmoke.swift -o "$OUT/snap-smoke"
  "$OUT/snap-smoke"
  exit
fi

if [[ "${1:-}" == --restore-only ]]; then
  # A distinct bundle gives the fake windows an app identity and isolates saved layouts from WindowDock.
  APP="$OUT/RestoreSmoke.app/Contents"
  mkdir -p "$APP/MacOS"
  cat > "$APP/Info.plist" <<PLIST
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>local.WindowDock.RestoreSmoke.p$$</string>
<key>CFBundleExecutable</key><string>restore-smoke</string>
<key>CFBundlePackageType</key><string>APPL</string>
</dict></plist>
PLIST
  build Tests/WindowDockUITests/StartupRestoreSmoke.swift -o "$APP/MacOS/restore-smoke"
  "$APP/MacOS/restore-smoke"
  exit
fi

build Tests/WindowDockUITests/WorkspaceBackgroundSmoke.swift Tests/WindowDockUITests/WindowSessionSmoke.swift \
  Tests/WindowDockUITests/WorkspaceActivationSmoke.swift Tests/WindowDockUITests/SpaceTransferSmoke.swift \
  -o "$OUT/workspace-smoke"
build Tests/WindowDockUITests/TabLayoutSmoke.swift -o "$OUT/tab-layout-smoke"

if [[ "${1:-}" == --stage-manager-only ]]; then
  previous_stage_manager="$(defaults read com.apple.WindowManager GloballyEnabled 2>/dev/null || echo unset)"
  restore_stage_manager() {
    case "$previous_stage_manager" in
      unset) defaults delete com.apple.WindowManager GloballyEnabled 2>/dev/null || true ;;
      1) defaults write com.apple.WindowManager GloballyEnabled -bool true ;;
      *) defaults write com.apple.WindowManager GloballyEnabled -bool false ;;
    esac
  }
  trap 'restore_stage_manager; rm -rf "$OUT"' EXIT
  defaults write com.apple.WindowManager GloballyEnabled -bool true
  sleep 2
  "$OUT/workspace-smoke" --stage-manager-only
  exit
fi

if [[ "${1:-}" == --tab-layout-only || "${1:-}" == --tab-title-only || "${1:-}" == --tab-bar-reveal-delay-only \
  || "${1:-}" == --vertical-tab-width-only \
  || "${1:-}" == --hover-help-only || "${1:-}" == --spring-load-only ]]; then
  "$OUT/tab-layout-smoke" "$@"
else
  "$OUT/workspace-smoke" "$@"
fi
if [[ $# -eq 0 || "${1:-}" == --new-tab-only ]]; then
  "$OUT/tab-layout-smoke" --new-tab-only
fi
if [[ $# -eq 0 ]]; then
  "$OUT/workspace-smoke" --activation-only
  "$OUT/tab-layout-smoke"
fi
