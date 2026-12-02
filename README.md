# WindowDock

Bring windows from different Mac apps together as tabs, just like in a browser.

![WindowDock screenshot](docs/screenshot.png)

## Install

On macOS 13 or later, download the DMG from [Releases](https://github.com/kamo-naoyuki/WindowDock/releases/latest), drag WindowDock to Applications, and open it. Allow WindowDock to manage windows in **System Settings → Privacy & Security → Accessibility**. Screen Recording is optional and enables window previews.

### Build from source

With Xcode Command Line Tools (Swift 5.10 or later) installed, run:

```sh
git clone https://github.com/kamo-naoyuki/WindowDock.git
cd WindowDock
bash build-app.sh
open dist/WindowDock.app
```

## Use

- **Add a window:** Drag it onto the tab bar, or click **+** and pick a window.
- **Switch windows:** Click a tab or press **Control+Tab** for the next one. Switching to another tab’s window from
  the Dock or by clicking the window also selects its tab and briefly shows the tab bar if it’s set to auto-hide.
- **Snap a workspace:** Drag its title bar to the left or right screen edge to fill half the screen, or to the top edge
  to fill the available screen area. A translucent preview appears before you release. With **When moving a window
  directly → Move the workspace with it**, dragging one of its windows to a screen edge snaps the workspace too;
  drag that window away again to get back the workspace's earlier size.
- **See two windows side by side:** Right-click the active tab and choose **Pane → Split Left and Right**.

[MIT License](LICENSE)
