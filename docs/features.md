# What AeroSpace Alpha adds

The full description of each feature summarised in the [README](../README.md).
Fixes taken from upstream are listed in [upstream-fixes.md](upstream-fixes.md).

## Adaptive widescreen layouts

A large monitor should feel comfortable with one window and useful with six.
Alpha adjusts the space used by your layout as you add windows or move them
between rows and columns.

<p align="center">
  <img src="assets/adaptive-widescreen-demo.gif" width="960" alt="Animated schematic: one centred window becomes two side by side, then three across; one moves below the other two, the windows form vertical stacks, and six windows fill three columns and two rows.">
</p>

*Illustrated layouts, not a screen recording. [Watch the video](assets/adaptive-widescreen-demo.mp4) · [View a still](assets/adaptive-widescreen-demo-preview.png).*

- **One window:** a narrow, centred working area.
- **Two columns, or a vertical stack:** a wider area with side margins.
- **Three or more columns:** use the full width.
- **One row:** keep space above and below. **Multiple rows:** use the full height.

These choices work independently: two windows above a third keep the side
margins while using the full height. Resize the splits as usual; uneven
proportions survive layout changes. Tiled windows have a configurable 200-point
minimum height on every display, so a vertical resize cannot collapse a stacked
window into a strip. Focus Mode and fullscreen remain available.

Enable this on the displays you choose and adjust the percentages to suit you.
The animation uses 33% and 66% widths, with 90% height for a single row. Normal
window gaps remain. See the [large-monitor setup](quick-start.md#add-margins-on-a-large-display)
for the four config lines, or the [build notes](personal-build.md#adaptive-widescreen-layouts)
for how layouts are counted and resized.

On other displays, the starter config centres a lone window at 66% width, or
50% on displays at least 2000 macOS display points wide. Multiple windows use
the normal tiling area. Both modes support resizing from the keyboard.

## Multi-monitor focus and movement that work

When the same app has windows on two monitors, macOS can give keyboard focus to the wrong one ([issue #101](https://github.com/nikitabobko/AeroSpace/issues/101)). Alpha uses SkyLight, a private macOS framework, to request a specific window. Starting with 2.4, Alpha does this for multi-window apps with either setting of “Displays have separate Spaces”.

- Hidden windows on a middle monitor no longer flicker back into view, see [below](#hidden-windows-stay-hidden).
- Reconfiguring displays, plugging in or waking, no longer crashes AeroSpace ([#2232](https://github.com/nikitabobko/AeroSpace/pull/2232)).
- A monitor that macOS has already dropped, as when the lid closes with external displays attached or every display is briefly off, no longer crashes AeroSpace in an endless retry; it borrows the nearest monitor until the next refresh. Fix from [AeroSpace-edge](https://github.com/vitorebatista/AeroSpace-edge) ([PR #64](https://github.com/vitorebatista/AeroSpace-edge/pull/64)).
- When a monitor reconnects, its workspaces return unless you moved them elsewhere. Starting with 2.4, Alpha uses the display identifier macOS provides, so a change in screen position needn’t break the match. Older saves and screens without an identifier use the top-left corner as a fallback. When you dock a laptop and the external display becomes the main one, unpinned workspaces move to it unless you put them on the laptop’s screen while docked.
- Tiles follow a Dock or resolution change on a monitor that kept its position; upstream re-reads monitor geometry only when a monitor is added or removed.
- Closing or opening the lid, plugging a monitor in or out, or waking the Mac re-tiles straight away, and once more when macOS has settled. Upstream notices the new screens only at the next unrelated event, often a click, so the tiles can keep in-between sizes until then.
- A cancelled focus request cannot steal focus from a newer one ([#2299](https://github.com/nikitabobko/AeroSpace/pull/2299)).
- Focus no longer flicks back to the app you just left when that app is slow to answer AeroSpace's check of which window has focus. The race is in upstream as well.
- Closing a window keeps you on its workspace, on its previous window or, if it was the last, on the empty workspace, where keystrokes go nowhere instead of into a hidden window. macOS hands focus to some other window, often the same app's window on another workspace, and upstream follows it there: closing a browser window you had just opened takes you to the browser window you keep open elsewhere.
- Switching workspaces on one monitor no longer silently changes the workspace on another when an app has windows on both ([#2280](https://github.com/nikitabobko/AeroSpace/pull/2280)).
- Two workspaces no longer alternate when an app, such as the Comet browser, reports a window as focused just after Alpha hides it. Alpha ignores that report for a second and returns the keyboard to the window you were using.
- If an app occupies another display in native macOS fullscreen, Alpha keeps your window in place when a move would put it behind that app. Exit fullscreen on the destination display and retry the move.
- `move --boundaries all-monitors-outer-frame --boundaries-action wrap-around-all-monitors` carries a window from the outer edge of the monitor row round to the opposite monitor ([#2319](https://github.com/nikitabobko/AeroSpace/pull/2319)).
- `move --boundaries all-monitors-outer-frame --tile-before-monitor` gives a multi-window workspace one move to tile along the requested axis before the next move crosses to a neighboring monitor.

Tested daily on three side-by-side monitors and a laptop.

Minimizing and restoring follow the monitor too ([#1](https://github.com/JasonBates/AeroSpace-Alpha/pull/1), [#2](https://github.com/JasonBates/AeroSpace-Alpha/pull/2), by Ka Ho Tam). A window minimized on a monitor other than the focused one stays minimized: AeroSpace no longer takes a click on a window or the Dock for a click on that monitor's empty desktop. A window restored from the Dock returns to the workspace it was minimized from, or to the workspace now shown on that monitor, and takes the focus.

## Focus Mode

Press **Option+Return** in the starter config to centre the focused window and
dim the others. Press it again, click outside, or switch workspace to return to
the tiled layout. Width and height can be resized while focused.

<p align="center">
  <img src="assets/focus-mode-demo.gif" width="720" alt="Animation: each window in a tiled layout is centred and highlighted in turn, then restored to its original position.">
</p>

The starter shortcut keeps the window on its current display:

```toml
alt-enter = 'focus-mode --stay-on-monitor'
```

Use `focus-mode` without that option to bring the window to the middle display
on a three-monitor desk, or the main display with two monitors. Existing users
can bind either command to their preferred shortcut.

## Floating windows that behave

- **`center`** centres a floating window on its monitor, shrinking it first if it is larger than the screen.
- **`resize` works on floating windows.** The window resizes around its centre and stays inside its monitor. `width` and `height` change one side; `smart` changes the longer side and `smart-opposite` the shorter, keeping the aspect ratio.
- **`move` nudges a floating window** in the given direction, by `--floating-pixels <n>` or a tenth of the monitor when the flag is omitted ([#2248](https://github.com/nikitabobko/AeroSpace/pull/2248)). With `--boundaries all-monitors-outer-frame`, keep nudging across a shared edge to move the window onto the next display. It stays floating and keeps focus if it had it.
- **Dragging a floating window to another monitor lands it where you drop it.** Stock AeroSpace often pulls the window back to the monitor it came from ([issue #347](https://github.com/nikitabobko/AeroSpace/issues/347)), and with three monitors a drag from the first to the third reliably ends on the second. A layout pass was moving the window while the drag handler was still catching up; the window is now left alone until the mouse button is released, then bound to the monitor under it. Fix offered upstream on that issue.

Together with `on-window-detected` a rule can open a window floating, sized and centred:

```toml
[[on-window-detected]]
    if.app-id = 'com.apple.QuickTimePlayerX'
    run = ['layout floating', 'resize smart 1600', 'center']
```

## Events for workspace bars

`aerospace subscribe` gains `window-closed` and `window-moved`, so a bar can follow windows without polling `list-windows`. `window-moved` also reports moves made by `on-window-detected` callbacks, and minimising or restoring a window.

## Hidden windows stay hidden

AeroSpace parks the windows of invisible workspaces in a bottom corner of their monitor. When a monitor sits between two others, both of its bottom corners touch a neighbour, macOS pulls the parked window back onto that neighbour, and it flickers at the edge of the screen. Such a monitor now parks hidden windows in the nearest clean outer corner of another monitor.

A parked window can leave a one-point sliver on screen. macOS can then report it as visible, so a browser may keep rendering a page in the background ([discussion #2323](https://github.com/nikitabobko/AeroSpace/discussions/2323)). Alpha covers each parking corner with a one-point opaque strip. Apps that respond to being covered can draw less often. The savings depend on the app. Set `hidden-windows-occlusion-cover = false` to turn this off.

## Windows stay put across a restart

AeroSpace keeps its layout in memory, so restarting it (an upgrade, a crash, Quit and reopen) used to file every open window afresh: `on-window-detected` callbacks ran again and windows landed wherever a new window would. Alpha saves the layout to `~/Library/Application Support/bobko.aerospace/layout.json` whenever it changes and applies it once at startup. Each window goes back to its workspace, its place in the tiling tree with its size, or its floating state, and each monitor shows the workspace it showed before.

After a refresh, Alpha captures the layout in memory. A background worker encodes it and replaces the file atomically. If several changes arrive during a write, only the latest one waits. A failed save leaves the previous file intact and a later refresh can retry. Quitting gives the worker the time left in the three-second shutdown budget. A crash or a timeout can lose the most recent changes.

A window is recognised by its macOS window id and the process that owns it, so this covers windows whose apps kept running. After a reboot or a new login nothing matches and startup behaves as before. `on-window-detected` callbacks do not run for a window that is put back, because it is not a new window. Windows opened while AeroSpace was not running are detected as usual and tiled after the restored ones. Minimized windows are not restored, and a window of a hidden app or in macOS native fullscreen keeps its workspace but not its exact tile. `restore-layout-on-startup = false` turns it off.

**New in the [v1.4 candidate](releases/1.4.md).** Floating windows remember their size and position relative to the display. A lone tile keeps its manual width adjustment across restarts. If the window returns on a different display, Alpha applies that adjustment to the width configured for that display. The first upgrade from v1.3 may need one manual resize because the old file omitted the adjustment.

If a window is missing for an entire session, Alpha can still restore its workspace, floating state and width adjustment on the next restart. Alpha discards the missing window’s old tile geometry. This also covers apps that were too slow to respond during startup.

## A native focused-window border

AeroSpace can draw the focused-window highlight itself: a coloured, rounded, click-through border that follows every focus change, move, resize and workspace switch. It started as upstream [PR #2107](https://github.com/nikitabobko/AeroSpace/pull/2107) and was reworked here for speed: the frame comes from the WindowServer rather than an Accessibility round trip, focus changes redraw at once, and while a mouse button is held the border follows the window at 60 Hz, so a dragged or resized window keeps its border. It replaces JankyBorders and needs no extra process. Off by default.

```toml
focused-window-border = true
focused-window-border-color = '0xff12B981'  # 0xAARRGGBB, as in JankyBorders
focused-window-border-width = 4
focused-window-border-radius = 10
focused-window-border-inset = 0             # pull the stroke into the window to hide corner-radius mismatches
```

In Alpha 2.4 the width can also depend on the display. For example, replace the scalar width above with this line to use 2 points on the laptop and 4 on other screens.

```toml
focused-window-border-width = [{ monitor."built-in" = 2 }, 4]
```

The first matching rule wins. The final number is the fallback. Zero hides the border on that screen. During a drag, the border follows the screen containing the window’s centre. Alpha draws the outline on the display’s pixel grid without changing tile sizes or gaps.

## Aspect ratio for a lone window

The single-window and accordion aspect-ratio work from upstream [PR #2093](https://github.com/nikitabobko/AeroSpace/pull/2093), adapted to the current code. Alpha's width rules build on it.
