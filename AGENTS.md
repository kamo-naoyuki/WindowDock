# WindowDock – Guide for Code Agents

macOS 13+ AppKit app (Swift 5.10, SwiftPM). It groups other apps' windows into a "workspace" and aligns them via the Accessibility API; it never embeds them. UI strings are Japanese keys passed through `L(...)`.

## Build / test

- `swift build` – debug build. `bash build-app.sh` → `dist/WindowDock.app` (signs, embeds Sparkle; without `VERSION`, the bundle is marked `WindowDockLocalBuild`, and `LocalBuildUpdatePolicy` refuses background update checks even when the shared preferences turn them on, so Sparkle doesn't replace the local build with the latest release; **Check for Updates…** still works). `build-dmg.sh` → DMG.
- `swift test` – runs only `Tests/WindowDockCoreTests` (needs full Xcode for XCTest).
- `Tests/WindowDockUITests/*Smoke.swift` are manual smoke harnesses against real windows; they are **not** SwiftPM targets. Run them with `Tests/WindowDockUITests/run-smoke.sh` (compiles them with every app source except `App.swift`, so move logic worth testing out of `App.swift`; `--tab-move-only` / `--window-drop-only` / `--activation-only` run subsets; `--stage-manager-only` turns Stage Manager on for the run and restores the setting on exit, so full runs skip it). They open real windows, so other apps' windows moving in front can cause hit-test failures.
- `docs/capture/capture.sh` – retakes the README screenshots in `docs/images` with stand-in apps (macOS 14+, Accessibility and Screen Recording; opens windows on the main display). Rerun it when the pictured UI changes, and look at the images before committing.
- If `xcode-select -p` points at the Command Line Tools and `swift` fails, prefix commands with `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`.
- `dist/` is build output; don't edit it.

## Formatting

Use the `nicklockwood/SwiftFormat` pre-commit hook, pinned in `.pre-commit-config.yaml`.
The first run builds and caches the formatter using the local Swift toolchain.
Install the commit hook once per clone:

```sh
uv tool install pre-commit
pre-commit install
```

The hook formats staged Swift files using `.swiftformat` (4-space indentation, 120-column line length).
Only whitespace and layout rules are enabled; code-refactoring rules are intentionally excluded.
If formatting changes a file, the commit stops: review the changes, stage them, and commit again.
Unstaged changes are temporarily stashed by `pre-commit`; if they conflict with formatting, the formatting changes are rolled back.
To format a file manually with the same version as CI, run `pre-commit run swiftformat --files <file.swift>`.
Use `pre-commit run swiftformat --all-files` to format all tracked Swift files.
The upstream hook declares `language: swift`, which lets pre-commit.ci load its Swift toolchain and run the formatter; do not replace it with `language: system` or skip it in CI.
The formatter version is pinned to the one used by pre-commit.ci's Swift runner test; both `swiftlang/swift-format` and newer SwiftFormat builds exceeded its 120-second environment-build limit. Check the actual CI build before updating the pin.

## Fixing bugs

When you find or are asked to fix a bug, follow this order:

1. Write a test that reproduces the bug: a unit test in `Tests/WindowDockCoreTests` (move the logic into `WindowDockCore` if needed), or a smoke check in `Tests/WindowDockUITests` for AppKit/Accessibility behavior.
2. Run it against the **unfixed** code and confirm it fails because of the bug.
3. Fix the code.
4. Rerun the test (`swift test` or `run-smoke.sh`) and confirm it passes, along with the existing tests.

## Release notes

- When a change is visible to users, add it to `release-notes/next.md` in the same commit (create the file if the last release used it up). Write what users can now do, not how it works, in all five languages with the same number of `- ` items under `## en`, `## ja`, `## zh`, `## ko` and `## es`. Only `**bold**` is supported. Use the UI wording from `Localization.swift`.
- Put `silent` on the first line when a version has only small fixes, so its notes don't open by themselves after updating.
- To release: `scripts/release_notes.py prepare <version>` renames `next.md` to `<version>.md`; commit it, then tag `v<version>`. The release workflow fails if the notes are missing or incomplete, and uses them for the app, Sparkle's update dialog (appcast) and the GitHub release.
- Local builds show `next.md` under **What's New…** in the app menu.

## Development plans

Write development and improvement plans in Japanese as `development/<plan-name>.md`, using a kebab-case plan name (e.g. `development/window-driven-workspace.md`).

## Targets

- `WindowDockCore` (`Sources/WindowDockCore`): pure, AppKit-free logic that is unit-testable. Put new pure logic here and test it.
  - `GridReflow.swift` – how window cells are reflowed when the grid size changes.
  - `WindowGeometry.swift` – frame/geometry math.
  - `ReleaseNotes.swift` – release notes format, and which versions' notes open after an update.
  - `PaneRatio.swift` – pane ratio presets, typed ratios and divider snapping; treats nested same-axis splits as one run of columns or rows.
  - `WorkspaceResize.swift` – workspace resize edge/grip hit areas and resized-frame math.
  - `LanguageResolver.swift` – picks the UI language from preferred languages.
  - `WindowDragTracking.swift` – `WindowServerWindow` and `WorkspaceWindowDragTracker`, which detects foreign-window drags from sampled WindowServer frames.
  - `LiveFollowCoverageRefreshThrottle.swift` – coalesces live-follow coverage refreshes by generation.
  - `WorkspaceTabDragRoute.swift` – decides whether a dragged tab stays in its workspace, transfers to another, or does nothing.
  - `WindowHitTesting.swift` – recognizes a click on an own window that just activated the app.
  - `AudioPlayback.swift` – which applications a process playing audio counts for (itself, its responsible process, their ancestors), and how long a stopped application stays audible.
  - `BrowserTabAudio.swift` – classifies a Chromium tab's accessibility label as playing, muted, another alert, or silent (playing/muted markers for every Chrome UI language).
  - `OtherSpaceWindowSearch.swift` – which window IDs are on other Spaces (absent from AX window lists), and the bounded element-number search that finds them.
  - `SpaceWorkspaceGroupLayout.swift` – which shown Spaces need a workspace sharing a workspace's tabs, and which of those workspaces should close.
  - `TabOverviewLayout.swift` – arranges the Control+Shift overview's tab thumbnails in rows (Mission Control style), and which thumbnail an arrow key moves to.
  - `MouseGesture.swift` – splits a held right button's path into strokes; one- or two-stroke gestures, their actions, and the saved per-action assignments (`MouseGestureConfiguration`).
  - `TabAppColor.swift` / `IconColor.swift` – tab colors by app: stable palette colors that differ between a tab bar's apps, and an app icon's main color from its pixels (nil for black, white or gray icons, which fall back to the palette).
- `WindowDock` (`Sources/WindowDock`): the app (depends on Core and Sparkle).

## Where things are (`Sources/WindowDock`)

| Concern | File |
|---|---|
| Entry point (`@main`), `AppDelegate`: menus, workspace list, restore on launch, global key/mouse monitors, cross-app window-drag polling, quit/restore | `App.swift` |
| Which workspace comes forward on app activation, Dock click/menu or Workspace menu, and sending the other workspaces back (`WorkspaceActivation`) | `WorkspaceActivation.swift` |
| One workspace = one `WorkspaceController` (owns the NSWindow, wires `WindowSession` ↔ views, NSWindowDelegate, picker, drop handling, returns moved/zoomed/minimized windows via `WindowEventObserver`; returning full-screen windows is opt-in) | `WorkspaceController.swift` |
| Model/state of a workspace: managed windows, grid cells, selection, sync/align/raise, suspend/resume, restore originals | `WindowSession.swift` |
| All Accessibility API calls (`WindowAccess`), `WindowAccessClient` (injectable for tests), `WindowCandidate`, window scanning, window-server list, Chromium tab-strip reading (`BrowserTabSource`, injectable) | `Accessibility.swift` |
| Workspace NSWindow (`WorkspaceWindow`), resize/drag background view, coverage | `WorkspaceBackgroundView.swift` |
| Tab bar, grid selectors, notices (an attention notice is the tab bar's ⚠︎ mark with hover text; panes never shrink for it), drop-target UI, tab context menu (`WorkspaceChromeView`), `WorkspaceNotice`, `WorkspaceSplitLayout` | `WorkspaceChromeView.swift` |
| Tab button (including its speaker while its window plays audio), tab-move drag session, per-pane tab drop overlay | `WorkspaceTabDrag.swift` |
| Applications playing audio, from Core Audio process objects (macOS 14.4+; notification-driven, no polling), narrowed to windows for Chromium browsers by reading their tab strips while audible; `isPlaying(_:)` drives tab speakers (`AudioPlaybackMonitor`) | `AudioPlaybackMonitor.swift` |
| Stops asking an app that doesn't answer Accessibility requests on the main thread until a background check finds it answers (`ApplicationResponsiveness`); periodic checks, presses and drags must go through it and `WindowSession.windowNumber(of:)` | `ApplicationResponsiveness.swift` (`run-smoke.sh --unresponsive-app-only`) |
| Per-application serial, latest-position-wins AX writer for live window following | `LiveWindowMover.swift` |
| Workspaces on other Spaces: a real `WorkspaceController` per shown Space holding some of a workspace's windows, sharing its tabs (`WindowSession.matchSharedWindows`) while fitting only that Space's windows; only the primary is listed, saved and restored (`AppDelegate.primary(of:)`; `allControllers` includes the others), and the others close when their Space holds none of the windows. A workspace with none of its windows on its Space is held ordered out (`WorkspaceWindow.holdsOrderedOut`), since ordering in a window on a hidden Space switches to that Space | `SpaceWorkspaceGroup.swift` (`run-smoke.sh --spaces-only`) |
| Control+Shift overview: numbered thumbnails of a workspace's other tabs spread over its panes; while shown, an active key event tap takes Control+Shift+arrows/Return/Esc from the front app (`TabOverviewKey`), and releasing Control+Shift switches to the picked thumbnail | `TabOverviewPanel.swift` (`run-smoke.sh --tab-preview-only` posts real keys) |
| Right-drag mouse gestures (opt-in): active event tap on its own thread that holds right presses over workspaces, replays plain clicks, shows the HUD, and runs the assigned action (`MouseGestureMonitor`); settings window like the keyboard shortcut one (`MouseGestureSettingsWindow`, saved in UserDefaults key `mouseGestureConfiguration`) | `MouseGestureMonitor.swift`, `MouseGestureSettings.swift` (`run-smoke.sh --mouse-gesture-only` uses the real pointer; the settings window is checked by `--shortcut-only`) |
| Pane grid layout (`WorkspaceGridSize` up to 4×4, `WorkspaceGridView`), including divider drags and ratio menus; the ratio label, prompt and right-clickable grid selectors are in the second file | `WorkspaceGridView.swift`, `PaneRatioControls.swift` (`run-smoke.sh --pane-ratio-only`) |
| Ctrl+Tab shortcut context, registered-window check for window drags (`WorkspaceWindowDragRegistration`) | `WorkspaceInput.swift` |
| "Add windows" sheet | `WindowPicker.swift` |
| What's New panel after updates and from the app menu (`ReleaseNotesPresenter`); waits while a workspace asks what to restore | `ReleaseNotesWindow.swift` (`run-smoke.sh --release-notes-only`) |
| Saved-tab restore (collect selections before registering any windows), inline thumbnail page shared with + | `WorkspaceRestore.swift`, `NewTabPage.swift` (`run-smoke.sh --restore-only` uses fixture windows and isolated defaults) |
| Persisted last session (`SavedWorkspace`, `SavedLayout`, stored in UserDefaults key `lastWindows`) | `SavedLayout.swift` |
| `L()` string lookup, en/zh/ko/es tables (Japanese text is the key) | `Localization.swift` |

Other: `Support/Info.plist`, `Support/AppIcon.*` (bundle resources), `Package.swift`, `build-app.sh`, `build-dmg.sh`.

## Data flow

1. `AppDelegate` creates a `WorkspaceController` per workspace (⌘N / restore).
2. The controller owns a `WindowSession` (model) and a `WorkspaceChromeView` (view). The session reports via callbacks (`onChange`, `onMessage`, `onPresentedFrames`, …) that the controller sets in `wireSession()`; the controller re-renders tabs (`renderTabs()`) and supplies target frames (`targetFrames()`).
3. Moving/resizing the workspace window → controller `windowDidMove/Resize` → `session.sync()` → `Accessibility.swift` sets positions/sizes of managed windows.
4. `AppDelegate` global monitors handle Ctrl+Tab and focus-by-click; a 50 ms timer tracks dragging of foreign windows into a workspace (`pollWindowDrag`).

## Conventions and gotchas

- UI and session code is `@MainActor`. Keep Accessibility calls behind `WindowAccessClient` so they can be faked.
- Add every user-visible string through `L("<Japanese key>")` and add its en/zh/ko/es entries in `Localization.swift`.
- A window may belong to only one workspace; `WindowSession.contains` enforces it.
- Windows must be restored to their original frames on release/quit (`restoreAll`, `ManagedWindow.restore`).
- Window-server coordinates (AX, top-left origin) differ from AppKit (bottom-left); see `pollWindowDrag` for the conversion.
- Update `README.md` when user-facing behavior or shortcuts change. Make the same change in its translations (`README.ja.md`, `README.zh.md`, `README.ko.md`, `README.es.md`), using the UI wording from `Localization.swift`.
- When committing, do not add a `Co-authored-by` trailer to commit messages.
