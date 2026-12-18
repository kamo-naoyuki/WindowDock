# WindowDock

Bring windows from different Mac apps together as tabs, just like in a browser.

![WindowDock screenshot](docs/screenshot.png)

## Install

On macOS 13 or later, download the DMG from [Releases](https://github.com/kamo-naoyuki/WindowDock/releases/latest), drag WindowDock to Applications, and open it. Allow WindowDock to manage windows in **System Settings → Privacy & Security → Accessibility**. Screen Recording is optional and enables window previews.

WindowDock uses Accessibility permission to read window information and move, resize, and bring other apps' windows to the front. Its source code is available on [GitHub](https://github.com/kamo-naoyuki/WindowDock) for anyone to review.

### Build from source

With Xcode Command Line Tools (Swift 5.10 or later) installed, run:

```sh
git clone https://github.com/kamo-naoyuki/WindowDock.git
cd WindowDock
bash build-app.sh
open dist/WindowDock.app
```

An app built this way doesn't update itself in the background; choose **Check for Updates…** or rebuild to update it.

## Use

- **Add a window:** Drag it onto the tab bar, or click **+** and pick a window.
- **Warnings:** When a window doesn't fit its pane or something else needs attention, an orange ⚠︎ appears in the tab
  bar. Hover over it to read the message. Panes and windows keep their size.
- **Rename a tab:** Right-click it and choose **Rename Tab…**. Choose **Use Window Title** to follow the window’s
  title again. Renaming a tab doesn’t change the original window’s title.
- **Tab names and controls:** Long tab names use the **×** button’s space while it is hidden, fading narrowly at the
  right edge. By default, **×** appears on the tab under the pointer. With **Settings → Show × Only on the Selected Tab**,
  it stays on the selected tab even when the pointer moves away. Pinned tabs never show **×**, and tab widths stay unchanged.
  Hover to see the full name, even when another app is active. The name disappears when the tab is no longer
  under the pointer. You can also use the window’s own close button or the tab’s right-click menu. Clicking **×**
  releases the tab; to close its window instead, choose **Settings → When clicking a tab’s × button → Close Window**.
- **Similar tab names:** When a name doesn't fit, a tab shortens the longest prefix it shares with another tab
  from the same app. The prefix ends between words, so letters or digits that just happen to match inside a word
  don't count. Other tabs can have unrelated names. At least the last two characters of the prefix stay
  visible with a leading fade. This is on by default; turn off
  **Shorten Common Prefixes in Tab Names from the Same App** in Settings to keep the beginning of every name.
- **Longer tab names:** Enable **Settings → Fade Tab Icons Behind Window Names (Show Longer Names)** to draw each
  tab's app icon faintly behind the start of its name, giving the name the icon's space. Choose how strongly the
  icon shows under **Settings → Faded Icon Opacity** (35% by default). This also applies to window names shown
  when you hover over a grouped app icon. Pinned and icon-only tabs keep their regular icons. This is off by default.
- **Names without icons:** Enable **Settings → Hide Icons in Tabs (Show Only Window Names)** to show only window
  names in tabs. Pinned tabs keep their icons. Turning this on turns off icon-only tabs and faded icons. This is off
  by default.
- **Group tabs by app:** Enable **Settings → Group Tabs by App Icon; Hover to Choose a Window** to give each app
  one tab. Click the icon once to bring its window forward (the selected or displayed window, otherwise the one you
  used most recently). Hover over the icon to see its windows, even for a single window; a bar at the left edge marks
  the window that clicking the icon opens. Drag an app icon along the tab bar to move its tabs together without changing
  their order in the chooser. Tabs are only as wide as their names need (with a minimum clickable width
  and a maximum width), and wrap onto more rows instead of scrolling. Rows are centered, and the chooser fits its
  contents without leaving an unused blank area. A longer name wraps onto up to three lines and is shortened beyond
  that; hover over it to see the whole name. If the rows cannot all fit on screen, use
  **‹ / ›** to change pages. Hover over a name to highlight it and preview that window; the icon itself shows no thumbnail.
  Click the name to switch, or use **×** at the tab's right edge just like on a regular tab. Right-click a name for the
  usual tab commands; there, tabs to the left or right mean that app's other windows listed before or after it. Drag a
  name out of the chooser to move just that window into a pane, to another workspace, or out of the workspace, as with
  a regular tab.
  Windows you've moved into a combined tab are still listed, grayed out; they open only with their combined tab, so
  clicking the icon opens one of the app's other windows. Grouping is off by default.
  Expanded tabs keep the normal speaker and status indicators and right-click commands. An app's collapsed icon
  also shows a speaker when any of its windows plays audio. Combined-layout tabs share a separate stack icon:
  hover to choose a layout, then select or release that whole layout without separating its windows by app.
- **Keep an app’s tabs together:** Enable **Settings → Keep Tabs from the Same App Together** to gather each app’s
  tabs beside its leftmost tab after additions or moves, preserving their relative order. This is off by default.
  Pinned tabs stay at the front and are grouped separately; combined tabs remain intact.
- **Color tabs by app:** Enable **Settings → Color Tabs by App** to give each app's tabs their own color, close to
  the app's icon. Apps with black, white or gray icons get other colors. To give different apps in a workspace
  different colors instead, choose **Settings → Tab Colors → Easy to Tell Apart**. A combined tab of one app's
  windows uses that app's color. This is off by default.
- **Tab panda:** Turn on **Settings → Show a Panda in the Selected Tab** to put a little panda beside the tab icon.
  When a narrow side tab bar has no room beside the icon and tab marks, the tab grows taller and the panda naps
  below the icon.
  It breathes under drifting Zs, occasionally wakes up to look around, and waddles over when you switch tabs.
  When the tab bar auto-hides, the panda lingers briefly, then jumps up and fades away. Reduce Motion disables
  these animations.
- **Search from a new tab:** Type an app, window, or workspace name. Each result is labeled: select a **Registered Tab**
  to switch to it, an **Unregistered Window** to add it, or an **App Not Running** to launch it and add its window.
  A **Running App** result opens a new window, even if its last window was closed. Press Return for the first match.
  **⌘F** searches registered tabs by default. To search the same windows and apps as a new tab, enable
  **Settings → Include Unregistered Windows and Apps in Find Window**.
- **Switch windows:** Click a tab or choose **Select This Tab** from its right-click menu. Use **Control+Tab** (next)
  and **Control+Shift+Tab** (previous) to cycle through the workspace’s tabs in order. If a tab’s window is on another
  desktop, you switch to that desktop.
  Switching to another tab’s window from the Dock or by clicking the window also selects its tab and briefly shows
  the tab bar if it’s set to auto-hide. To change how long it stays visible, go to **Settings → Tab Bar Auto-Hide
  Delay (Seconds)…**. Leave the field blank for the defaults: 0.8 seconds after the pointer leaves and 1.5 seconds
  after switching tabs. The reveal delay when hovering at the tab-bar edge (or menu bar, if enabled) is also
  adjustable in **Settings**.
  While dragging a file or text, hold it over a tab to switch to that window and drop it there, like Finder’s
  spring-loaded folders.
- **See all tabs at once:** Hold **Control+Shift** for a moment to spread thumbnails of the workspace's other tabs
  over it. Press the number shown on a thumbnail (still holding Control+Shift) or click it to switch; the tenth is 0.
  Release the keys to close. While holding Control+Shift you can also pick a thumbnail with the arrow keys, then press
  Return or release the keys to switch to it; Esc closes the thumbnails without switching. Thumbnails of windows on
  another desktop show the same overlapping-rectangles icon as their tabs.
  Turn the thumbnails off or change how long to hold in **Keyboard Shortcuts** settings.
- **Mouse gestures:** Turn on **Use Mouse Gestures** in **Settings → Mouse Gestures…**, then hold the right button
  over a workspace or one of its windows, drag, and release. By default ← and → switch to the previous and next tab,
  ↑ returns to the previously used tab, ↓ opens a new tab, and ↑← / ↑→ switch to the previous and next workspace.
  In the same settings you can turn each action on or off and give it any one- or two-stroke gesture, including
  pane switching, window search, adding or releasing windows, and minimizing or maximizing the workspace.
  You can also assign gestures to pin/unpin a tab or pane, split a pane left/right or top/bottom, or remove all splits
  and return to one pane; these actions have no gesture by default. A right-click without dragging still opens the context
  menu when you release it. Hold ⌘, ⌥, ⌃ or ⇧ to right-drag inside an app as usual.
- **Snap a workspace:** Enable **Snap Workspace to Screen Edges** in **Settings**, then drag its title bar to the left
  or right screen edge to fill half the screen, or to the top edge to fill the available screen area. A translucent
  preview appears before you release. With **When moving a window directly → Move the workspace with it**, dragging
  one of its windows to a screen edge snaps the workspace too; drag that window away again to get back its earlier size.
- **See two windows side by side:** Right-click the active tab and choose **Pane → Split Left and Right**.
  Drag the divider to resize the panes. With **When moving a window directly → Move the workspace with it**,
  you can also drag either window’s inner edge to move the same divider. A pane stops shrinking at the smallest size
  of the window it shows; windows in background tabs don't hold it open.
- **Windows on other desktops:** When you go to another desktop that holds some of a workspace's windows, the
  workspace appears there too with the same tabs, and its panes show the windows on that desktop. An
  overlapping-rectangles icon marks tabs whose windows are on another desktop; click one to switch to that desktop.
  The workspace leaves a desktop once none of its windows remain there, and closing it on any desktop closes it
  everywhere. **+** and restoring saved tabs also find windows on other desktops.
- **View images and videos full screen:** Use the viewer’s full-screen button as usual. By default, WindowDock leaves its
  full-screen Space alone, including on a second display. Exit full screen to use the window in its workspace again.

## Features

- **Tabs for windows from any app**, mixed freely in one tab bar
- **Move, resize, maximize, or snap the workspace** and its windows together
- Move a tabbed window directly to move the whole workspace with it or put the window back in its pane
- **Split panes up to 4×4**, including nested splits; drag dividers to resize and double-click to equalize. Turn off
  double-click equalizing or adjust the divider width in **Settings**
- **Combine shown panes into one tab** and return to the same split later
- **Pin a pane** to keep it in view while switching tabs; pin tabs to the front of the tab bar
- **Multiple workspaces:** rename, merge, and move tabs between them. In **Settings**, choose whether a tab dropped
  outside its workspace is released, closes its window, or starts a new workspace
- **Restore workspaces and tabs** the next time you open WindowDock; choose whether to confirm, automatically restore
  matching open windows, or start with a fresh workspace in **Settings**
- Automatically add new windows from apps you choose to a workspace and switch to their tabs; to keep them in the
  background, turn off **Settings → Switch to tabs of automatically added windows**
- **+** opens a new window of any installed app, launching it if needed, and adds it as a tab
- **Find any window, tab, or workspace by name** (**⌘F**)
- Customizable keyboard shortcuts for tabs, panes, and workspaces, including next tab, tab by number
  (**Control+Shift+1–9** and **0**), and previously used tab (**Control+Shift+Delete**)
- Hold **Control+Shift** to see thumbnails of the other tabs and pick one with the arrow keys
- Optional right-button mouse gestures you can assign to actions
- Hover a tab to preview its window or, optionally, to switch to it; turn previews off or adjust either hover delay
  in **Settings**. Scroll over the tab bar to switch tabs (optional) and Shift-scroll to reorder them.
- Hold a dragged file or text over a tab to switch to that window and drop it there
- **Audio indicators on tabs**, including window-level detection in Chrome and other Chromium browsers
  (macOS 14.4 or later); turn them off in **Settings**
- Choose the default tab bar position for new workspaces in **Settings**; saved workspaces keep their own positions
- Adjust the width of vertical tab bars in **Settings**
- Choose whether tabs created with **+** or manually added from the window picker go at the end or after the
  selected tab in **Settings**; automatically added windows stay at the end
- Clicking a window or its app in the Dock selects its tab
- **Works across Mac desktops** and with Stage Manager
- Tab bar on any edge of the workspace, with auto-hide, icon-only, name-only or compact tabs, per-app tab colors,
  two rows when crowded, and adjustable opacity
- Browser-style tab commands: sort by app or window name, and release or close tabs to the left, to the right, or
  all others
- **Windows stay the apps' own windows** and return to their original positions when released or when you quit
- English, Japanese, Chinese, Korean, and Spanish; choose the app language in **Settings** and restart WindowDock
- Open WindowDock automatically when you log in, from **Settings**
- Automatic updates; choose whether to check for, and download and install, updates automatically in **Settings**
- Free and open source; macOS 13 or later

[MIT License](LICENSE)
