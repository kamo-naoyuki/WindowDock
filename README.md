# WindowDock

English · [日本語](README.ja.md) · [简体中文](README.zh.md) · [한국어](README.ko.md) · [Español](README.es.md)

Bring windows from different Mac apps together as tabs, just like in a browser.

![A workspace showing a web page, notes and a chat side by side, with a tab for each window](docs/images/panes.png)

A **workspace** is a frame with a tab bar. Each **tab** is a real window of another app, and the workspace moves and
resizes them together. You can show one window at a time, or several side by side in **panes**. The windows stay the
apps' own windows and return to their original positions when you release them or quit WindowDock.

**Contents:** [Install](#install) · [Get started](#get-started) · [Tabs](#tabs) · [Panes](#panes) ·
[Workspaces](#workspaces) · [Look of the tab bar](#look-of-the-tab-bar) · [Mouse gestures](#mouse-gestures) ·
[Shortcuts](#shortcuts) · [Other settings](#other-settings)

## Install

1. On macOS 13 or later, download the DMG from
   [Releases](https://github.com/kamo-naoyuki/WindowDock/releases/latest).
2. Drag WindowDock to Applications and open it.
3. Allow WindowDock in **System Settings → Privacy & Security → Accessibility**. It uses this permission to read window
   information and to move, resize, and bring other apps' windows to the front.
4. Optional: allow **Screen Recording** too, to see window previews.

WindowDock is free and open source, so anyone can review its
[source code](https://github.com/kamo-naoyuki/WindowDock).

<details>
<summary>Build from source</summary>

With Xcode Command Line Tools (Swift 5.10 or later) installed, run:

```sh
git clone https://github.com/kamo-naoyuki/WindowDock.git
cd WindowDock
bash build-app.sh
open dist/WindowDock.app
```

An app built this way doesn't update itself in the background; choose **Check for Updates…** or rebuild to update it.

</details>

## Get started

### 1. Add windows

Drag a window onto the tab bar.

![Dragging an editor window onto the tab bar; a faded tab shows where it will go](docs/images/add-window.png)

Or click **+** and pick an open window, or an app to open a new window of.

![The New Tab page with open windows and installed apps](docs/images/new-tab.png)

### 2. Switch between them

Click a tab, or press **Control+Tab** (next) and **Control+Shift+Tab** (previous).

![A workspace with five tabs from different apps](docs/images/tabs.png)

### 3. Release them

Click **×** on a tab to release its window from the workspace. The window stays open. To close the window instead, choose
**Settings → When clicking a tab’s × button → Close Window**.

## Tabs

### See all tabs at once

Hold **Control+Shift** for a moment to see thumbnails of the other tabs. Press a number, or pick one with the arrow
keys and release.

![Numbered thumbnails of the other tabs over the workspace](docs/images/tab-overview.png)

<details>
<summary>Details</summary>

- Press the number shown on a thumbnail while still holding Control+Shift, or click the thumbnail. The tenth is 0.
- After picking a thumbnail with the arrow keys, press Return or release the keys to switch to it. Esc closes the
  thumbnails without switching.
- Thumbnails of windows on another desktop show the same overlapping-rectangles icon as their tabs.
- Turn the thumbnails off or change how long to hold in **Keyboard Shortcuts** settings.

</details>

### Preview a tab

Point at a tab to preview its window. Turn previews off or change the delay in **Settings**; you can also choose to
switch to a tab just by pointing at it.

![Pointing at the Trip budget tab shows a thumbnail of its window](docs/images/tab-preview.png)

### Find a tab by name

Press **⌘F** and type an app, window, or workspace name. Press Return for the first match.

![The search panel listing the workspace's tabs](docs/images/find-window.png)

<details>
<summary>Details</summary>

- **⌘F** searches registered tabs. To also search other windows and apps, enable
  **Settings → Include Unregistered Windows and Apps in Find Window**.
- The **+** page has the same search, and always includes them. Each result is labeled:
  - **Registered Tab**: switches to it.
  - **Unregistered Window**: adds it.
  - **Running App**: opens a new window, even if the app's last window was closed.
  - **App Not Running**: launches the app and adds its window.

</details>

### Group tabs by app

Give each app a single tab, and point at its icon to choose a window. Turn on
**Settings → Group Tabs by App Icon; Hover to Choose a Window**.

![Pointing at the browser's icon lists its two windows](docs/images/group-by-app.png)

<details>
<summary>Details</summary>

**Icons**

- Click an icon once to bring the app's window forward: the selected or displayed one, otherwise the one you used most
  recently. In the list, a bar at the left edge marks that window.
- Drag an icon along the tab bar to move its tabs together. Their order in the list doesn't change.
- An icon shows a speaker when any of the app's windows plays audio. The icon itself shows no thumbnail.

**The list of windows**

- Click a name to switch, or point at it to preview the window. **×** and right-click work as on a regular tab; there,
  tabs to the left or right mean that app's other windows listed before or after it.
- Drag a name out of the list to move just that window into a pane, to another workspace, or out of the workspace.
- Names wrap onto up to three lines, and tabs wrap onto more rows. If they can't all fit on screen, use **‹ / ›** to
  change pages.

**With combined tabs**

- Combined tabs share a separate stack icon. Point at it to choose a layout, then select or release that whole layout.
- Windows in a combined tab are still listed under their app, grayed out. They open only with their combined tab.

To keep separate tabs but place each app's tabs next to each other, enable
**Settings → Keep Tabs from the Same App Together** instead. Tabs gather beside the app's leftmost tab and keep their
order. Pinned tabs stay at the front and are grouped separately; combined tabs remain intact.

</details>

### Rename, pin, close and sort

Right-click a tab to:

- **Rename** it with **Rename Tab…**. The window's own title doesn't change. **Use Window Title** undoes it.
- **Pin** it to the front of the tab bar.
- **Release or close** the tabs to its left, to its right, or all others.

To sort tabs by app or window name, use **Sort Tabs** in the menu bar.

### More about tabs

- Drop a file or text into another tab's window: drag it over the tab, hold until the window appears, then drop it
  there, like Finder’s spring-loaded folders.
- Tabs show a speaker while their window plays audio (macOS 14.4 or later). In Chrome and other Chromium browsers this
  works per window. Turn it off in **Settings**.
- Scroll over the tab bar to switch tabs (optional), or Shift-scroll to reorder them.
- Clicking a window, or its app in the Dock, also selects its tab.
- An orange ⚠︎ in the tab bar means something needs attention, such as a window that doesn't fit its pane. Point at it
  to read the message. Panes and windows keep their size.

## Panes

### Split a workspace

Right-click the active tab and choose **Pane → Split Left and Right**. Drag the divider to resize the panes.

![Two windows side by side in one workspace](docs/images/split.png)

You can split panes again, up to 4×4, as in the picture at the top of this page.

<details>
<summary>Details</summary>

- To set an exact ratio, right-click a divider and pick one such as **70 : 30**. This moves only the panes beside it. To
  set all the columns or rows at once, right-click the column or row count at the right of the tab bar, or use
  **Pane → Left and Right Ratio** in a tab's menu. **Other Ratio…** takes any ratio, such as 50:30:20.
- The ratio is shown while you drag a divider. To make it stop at round ratios such as 1:1 or 1:2, turn on **Settings →
  Snap Pane Dividers to Round Ratios** (off by default). Hold ⌘ to drag freely.
- Double-click a divider to make the panes equal. Turn this off or change the divider's width in **Settings**.
- Pin a pane to keep it in view while you switch tabs.
- A pane stops shrinking at the smallest size of the window it shows. Windows in background tabs don't hold it open.
- With **When moving a window directly → Move the workspace with it**, you can also drag either window's inner edge to
  move the divider.

</details>

### Combine panes into one tab

Click the stack button to the right of the tabs to turn the panes you see into a single tab. Click that tab later to
return to the same split; click the button again to separate it.

![Three windows combined into the first tab](docs/images/combined-tab.png)

## Workspaces

- **Use several workspaces.** Rename them, merge them, and move tabs between them. In **Settings**, choose whether a tab
  dropped outside its workspace is released, closes its window, or starts a new workspace.
- **Move and resize everything together.** Moving, resizing, or maximizing a workspace takes its windows along. When you
  move a window directly, either the workspace moves with it or the window goes back to its pane; choose which under
  **When moving a window directly**.
- **Restore them next time.** WindowDock can bring back your workspaces and tabs when you open it. In **Settings**,
  choose to confirm first, restore matching open windows automatically, or start fresh.
- **Add new windows automatically.** Choose apps whose new windows join a workspace. WindowDock switches to their tabs
  unless you turn off **Settings → Switch to tabs of automatically added windows**.

<details>
<summary>Snap a workspace to a screen edge</summary>

With **Settings → Snap Workspace to Screen Edges** on (the default), drag the workspace's title bar to the left or right
screen edge to fill half the screen, or to the top edge to fill the available screen area. A translucent preview appears
before you release.

With **When moving a window directly → Move the workspace with it**, dragging one of its windows to a screen edge snaps
the workspace too. Drag that window away again to get back its earlier size.

</details>

<details>
<summary>Windows on other desktops</summary>

- When you go to another desktop that holds some of a workspace's windows, the workspace appears there too with the same
  tabs. Its panes show the windows on that desktop.
- An overlapping-rectangles icon marks tabs whose windows are on another desktop. Selecting one switches to that
  desktop.
- The workspace leaves a desktop once none of its windows remain there. Closing it on any desktop closes it everywhere.
- **+** and restoring saved tabs also find windows on other desktops.
- WindowDock also works with Stage Manager.

</details>

<details>
<summary>Full-screen images and videos</summary>

Use the viewer’s full-screen button as usual. By default, WindowDock leaves its full-screen Space alone, including on a
second display. Exit full screen to use the window in its workspace again.

</details>

## Look of the tab bar

### Position

Put the tab bar on any edge of the workspace. **Settings** has the default position for new workspaces and the width of
vertical tab bars; saved workspaces keep their own positions.

![The tab bar on the left side of the workspace](docs/images/side-tabs.png)

### Colors

Turn on **Settings → Color Tabs by App** to give each app's tabs a color close to its icon.

![Tabs colored by app](docs/images/tab-colors.png)

Apps with black, white, or gray icons get other colors. To give the apps in a workspace colors that differ more, choose
**Settings → Tab Colors → Easy to Tell Apart**. A combined tab of one app's windows uses that app's color.

### Panda

Turn on **Settings → Show a Panda in the Selected Tab** and a little panda naps there, and waddles over when you switch
tabs.

![A panda sleeping in the selected tab](docs/images/panda.png)

<details>
<summary>What else the panda does</summary>

It breathes under drifting Zs and occasionally wakes up to look around. In a narrow side tab bar without room beside the
icon, the tab grows taller and the panda naps below the icon. When the tab bar auto-hides, the panda lingers briefly,
then jumps up and fades away. Reduce Motion disables these animations.

</details>

### Names, icons and hiding

All of these are in **Settings**. You can also make tabs compact, show only icons, use two rows when crowded, and adjust
the tab bar's opacity.

| Setting | What it does | Default |
|---|---|---|
| **Shorten Common Prefixes in Tab Names from the Same App** | Shortens the start of a name that an app's tabs share, so that you see the part that differs | On |
| **Fade Tab Icons Behind Window Names (Show Longer Names)** | Draws the icon faintly behind the name, for longer names. Set its strength under **Faded Icon Opacity** (35%) | Off |
| **Hide Icons in Tabs (Show Only Window Names)** | Shows only names. Turns off icon-only tabs and faded icons | Off |
| **Show × Only on the Selected Tab** | Keeps **×** on the selected tab instead of the tab under the pointer | Off |
| **Tab Bar Auto-Hide Delay (Seconds)…** | How long an auto-hiding tab bar stays visible | 0.8 s after the pointer leaves, 1.5 s after switching tabs |

<details>
<summary>Details</summary>

- Point at a tab to see its full name, even when another app is active.
- A long name uses the space of the **×** button while that is hidden. Pinned tabs never show **×**.
- Shortened prefixes end between words, and at least their last two characters stay visible. Letters or digits that just
  happen to match inside a word don't count.
- Faded icons also apply to the names listed for a grouped app icon. Pinned and icon-only tabs keep their regular icons.
- Pinned tabs keep their icons when icons are hidden.
- An auto-hiding tab bar also appears briefly when you switch to another tab's window from the Dock or by clicking the
  window. The delay before it appears when you point at the tab-bar edge (or menu bar, if enabled) is adjustable too.

</details>

## Mouse gestures

Turn on **Use Mouse Gestures** in **Settings → Mouse Gestures…**. Then hold the right button over a workspace, drag, and
release.

| Drag | Action |
|---|---|
| ← / → | Previous / next tab |
| ↑ | Previously used tab |
| ↓ | New tab |
| ↑← / ↑→ | Previous / next workspace |

Change these, or give other actions a gesture, in the same window.

<img src="docs/images/mouse-gestures.png" alt="The Mouse Gestures settings window" width="480">

<details>
<summary>Details</summary>

- Each action can have any one- or two-stroke gesture. The others include switching panes, finding a window, adding or
  releasing windows, minimizing or maximizing the workspace, pinning a tab or pane, splitting a pane, and removing all
  splits.
- A right-click without dragging still opens the context menu, when you release the button.
- Hold ⌘, ⌥, ⌃ or ⇧ to right-drag inside an app as usual.

</details>

## Shortcuts

| Keys | Action |
|---|---|
| **Control+Tab** / **Control+Shift+Tab** | Next / previous tab |
| Hold **Control+Shift** | Show thumbnails of the other tabs |
| **Control+Shift+1–9**, **0** | Switch to a tab by number |
| **Control+Shift+Delete** | Previously used tab |
| **⌘F** | Find a tab |

Change these and set shortcuts for panes and workspaces in **Keyboard Shortcuts** settings.

## Other settings

- **Language:** English, Japanese, Chinese, Korean, or Spanish. Restart WindowDock after changing it.
- **New tabs:** Put tabs you add at the end or after the selected tab. Automatically added windows always go at the end.
- **Login:** Open WindowDock automatically when you log in.
- **Updates:** Choose whether to check for, and to download and install, updates automatically. After an update, **What’s New** shows what changed; open it any time from the **WindowDock** menu, or stop it from opening in **Settings**.

[MIT License](LICENSE)
