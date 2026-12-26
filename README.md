<p align="center">
  <img src="docs/assets/alpha-logo.svg" width="96" alt="AeroSpace Alpha logo">
</p>

<h1 align="center">AeroSpace α</h1>

<p align="center">
  <strong>AeroSpace for big screens and multiple monitors.</strong>
</p>

<p align="center">
  One window sits at a comfortable reading width. Three fill the screen side by side.<br>
  Focus Mode brings one window front and centre and dims the rest.<br>
  Move a window to another display and keep typing right where you left off.
</p>

<p align="center">
  Already using <a href="https://github.com/nikitabobko/AeroSpace">AeroSpace</a> on macOS? Keep your config and shortcuts.
</p>

<p align="center">
  <a href="https://github.com/JasonBates/AeroSpace-Alpha/releases/latest"><strong>Download Alpha</strong></a> ·
  <a href="docs/releases/2.5.md">What’s new in 2.5</a> ·
  <a href="docs/quick-start.md">Quick start</a> ·
  <a href="docs/features.md">Features</a> ·
  <a href="docs/upstream-fixes.md">Included fixes</a> ·
  <a href="docs/personal-build.md">Build notes</a> ·
  <a href="LICENSE.txt">MIT</a>
</p>

<p align="center">
  <img src="docs/assets/alpha-overview.gif" width="960" alt="One centred window grows into a three-window layout. Focus Mode brings Research forward. Moving it to a second display recentres the other two windows.">
</p>

<p align="center">
  <em>Illustration with <a href="docs/quick-start.md#add-margins-on-a-large-display">adaptive layout</a> and the <a href="docs/features.md#a-native-focused-window-border">window border</a> enabled.</em>
  · <a href="docs/assets/alpha-overview.mp4">Watch the video</a> · <a href="docs/assets/alpha-overview.png">View a still</a>
</p>

## Why try Alpha?

**Does a single browser window need your whole screen?** Turn on adaptive layout for that screen. Start with one centred column at 33% width. Add a second and the pair expands to 66%. A third uses the full width. You can adjust the first two percentages.

**Want to concentrate without rearranging your windows?** Press Option+Return in the starter config to centre the active window and dim the rest. Press it again to put the window back in its tile.

**Two terminals, two screens. Which one gets your keystrokes?** Alpha targets the window you select, even when the same app is open on both displays. An optional built-in border shows where your next keystroke will go.

Alpha replaces the stock [AeroSpace](https://github.com/nikitabobko/AeroSpace) tiling window manager for macOS. It includes [selected fixes from upstream contributors](docs/upstream-fixes.md) and uses [private macOS functions for cross-display focus](#things-to-know).

## What you get

- **Multi-monitor focus and movement.** Pick a window from an app’s Window menu and Alpha reveals its workspace on the display it belongs to. Reconnect a monitor and its workspaces can follow it, even if you moved the screen.
- **Adaptive widescreen layouts.** One window sits centred at a comfortable width; the layout widens as you add columns and rows.
- **Focus Mode.** Centre the window you are working in and dim the rest, then go back to your tiles.
- **Floating windows that behave.** Resize, centre and nudge them from the keyboard, place them by rule, and drag them across monitors without a jump back.
- **Layout restoration.** Reopen AeroSpace and return to the same workspaces, tiles and floating windows.
- **A native focused-window border**, with no extra daemon.
- **Selected upstream fixes**, with links to their authors’ contributions.

Everything else is upstream AeroSpace, and its [guide](https://nikitabobko.github.io/AeroSpace/guide) applies.

## Download

### Homebrew

```sh
brew install --cask jasonbates/tap/aerospace-alpha
```

Uninstall stock AeroSpace first (`brew uninstall --cask aerospace`), because both use the same app name and command. If Homebrew asks about trust, run `brew trust --cask jasonbates/tap/aerospace-alpha` and install again. Then launch AeroSpace and grant Accessibility access when asked. `brew upgrade --cask aerospace-alpha` updates it and quits the running copy, so open it again afterwards. The [tap](https://github.com/JasonBates/homebrew-tap) explains how each download is checked.

### Manual install

Each release on the [Releases page](https://github.com/JasonBates/AeroSpace-Alpha/releases/latest) is a zip with `AeroSpace.app`, the `aerospace` CLI, man pages and shell completion.

1. Quit stock AeroSpace if it is running.
2. Unzip, move `AeroSpace.app` to `/Applications` and `bin/aerospace` somewhere on your `PATH`.
3. Launch it and grant Accessibility access when asked, as with upstream.

Your existing `~/.aerospace.toml` keeps working. With no config, Alpha uses its starter config, which needs nothing but a normal keyboard: Option+H/J/K/L focuses windows, adding Shift moves them, Option+Return toggles Focus Mode and Option+Shift+Return toggles fullscreen. The [quick start](docs/quick-start.md) lists every shortcut and the large-monitor settings. These defaults apply to builds containing the current starter config; older releases may still ship the upstream defaults.

To go back to stock AeroSpace, remove the Alpha-only keys from your config first, because stock rejects them.

**Provided as is, without warranty of any kind, express or implied. Use at your own risk.** Support is best effort, and the [MIT licence](LICENSE.txt) has the full terms. [Discussions](https://github.com/JasonBates/AeroSpace-Alpha/discussions), [issues](https://github.com/JasonBates/AeroSpace-Alpha/issues) and pull requests are welcome.

## Recommended: Caps Lock as the modifier

Alpha works out of the box with the Option key, and no keyboard remapper is required. Once you know you want to keep it, I recommend the setup I use every day: [Karabiner-Elements](https://karabiner-elements.pqrs.org) turns Caps Lock into a modifier that belongs to the window manager alone.

The reason is collisions. Option types characters on many keyboard layouts, and most other modifier combinations are already taken by some app. One Karabiner rule makes Caps Lock send Ctrl+Option+Cmd while held, a combination no app uses, and Escape when tapped. Every window-manager shortcut then becomes Caps Lock plus one key, under the little finger, and nothing in any app stops working.

These are the bindings I use on both of my Macs:

| Keys | What it does |
|---|---|
| Caps + H / J / K / L, or the arrows | Focus the window in that direction, crossing monitors at the edge |
| Caps + Shift + H / J / K / L | Move the window that way: within the workspace first, then to the next monitor |
| Caps + 1 to 9 | Go to that workspace |
| Caps + Shift + 1 to 9 | Send the window to that workspace |
| Caps + Tab | Back to the previous workspace |
| Caps + Shift + Tab | Move the workspace to the next monitor |
| Caps + Z | Focus Mode |
| Caps + Return | Fullscreen |
| Caps + F | Switch the window between floating and tiled |
| Caps + minus / equal | Make the window narrower or wider |
| Caps + 0 | Even out the sizes |
| Caps + Q | Close the window |
| Caps alone, tapped | Escape |

In the config, Caps + H is written `ctrl-alt-cmd-h`:

```toml
ctrl-alt-cmd-h = 'focus --boundaries all-monitors-outer-frame left'
ctrl-alt-cmd-shift-h = 'move --tile-before-monitor --boundaries all-monitors-outer-frame left'
ctrl-alt-cmd-z = 'focus-mode'
```

I also pair it with [SwipeAeroSpace](https://github.com/MediosZ/SwipeAeroSpace), which changes workspace on a three-finger swipe. The [setup guide](docs/agent-setup.md) has the Karabiner rule, a starting config close to these bindings and the swipe setup, written so that you can hand it to an AI coding assistant or follow it yourself. Both apps are conveniences: every layout feature works without them.

## How it relates to AeroSpace

AeroSpace is a superb project: i3-style tiling on macOS, a plain-text config, a scriptable CLI, and no need to disable SIP. Alpha is developed while waiting for upstream fixes. It combines selected upstream contributions with features of its own.

<p align="center">
  <img src="docs/assets/how-alpha-differs.svg" width="100%" alt="Three layers: upstream AeroSpace at the bottom, included upstream fixes in the middle, Alpha's own features on top">
</p>

The bottom layer is upstream `main`. The middle layer is a set of selected upstream pull requests, adapted where needed to work together and with the current base. The top layer is what I built for a three-monitor desk and a laptop. The core project and its original design belong to upstream, and the credit for them belongs there.

Both projects use an undocumented macOS function to identify windows. Alpha also calls two private SkyLight functions to direct keyboard focus to a specific window across monitors. See [the fallback behaviour](#things-to-know) for what happens if a macOS update changes those functions.

## The features in more detail

Each section here is a summary. [docs/features.md](docs/features.md) has the full behaviour, the config keys and the commands.

### Multi-monitor focus and movement

When you have terminals on two monitors, macOS can raise the one on the right and send your keystrokes to the one on the left ([issue #101](https://github.com/nikitabobko/AeroSpace/issues/101)). Alpha 2.4 asks macOS to focus the exact window you chose, whether “Displays have separate Spaces” is on or off.

Choose a window from the active app’s **Window** menu and Alpha reveals its workspace. Close the last window on a workspace and Alpha takes keyboard focus so a second ⌘W won’t close a hidden window.

Use `move` to send a window across monitors or wrap it around the row. If an app occupies the destination display in native macOS fullscreen, Alpha leaves your window in place. Exit fullscreen on that display and try again.

Alpha re-tiles when you close the lid, connect a display or wake your Mac. When macOS identifies a returning display, its workspaces can follow it to a new position. Workspaces you moved yourself stay where you put them. [More about multi-monitor behaviour](docs/features.md#multi-monitor-focus-and-movement-that-work).

### Adaptive widescreen layouts

A large monitor should feel comfortable with one window and useful with six. Alpha changes how much of the screen the layout uses as you add windows: a lone window is narrow and centred, two columns get side margins, three or more use the full width, and a single row keeps space above and below.

<p align="center">
  <img src="docs/assets/adaptive-widescreen-demo.gif" width="960" alt="Animated schematic: one centred window becomes two side by side, then three across; one moves below the other two, the windows form vertical stacks, and six windows fill three columns and two rows.">
</p>

*Illustrated layouts, not a screen recording.*

You choose the displays it applies to and the percentages. `resize --independent` changes one column's width and leaves its neighbours alone ([v1.1 notes](docs/releases/1.1.md)). [More](docs/features.md#adaptive-widescreen-layouts), or the [four config lines](docs/quick-start.md#add-margins-on-a-large-display).

### Focus Mode

One shortcut centres the focused window and dims the others. Press it again, click outside or switch workspace to return to the tiled layout. [More](docs/features.md#focus-mode).

<p align="center">
  <img src="docs/assets/focus-mode-demo.gif" width="720" alt="Animation: each window in a tiled layout is centred and highlighted in turn, then restored to its original position.">
</p>

### Floating windows

`center`, `resize` and `move` work on floating windows, so a rule can open a window floating, sized and centred. Dragging a floating window to another monitor lands it where you drop it; stock AeroSpace often pulls it back ([issue #347](https://github.com/nikitabobko/AeroSpace/issues/347)). [More](docs/features.md#floating-windows-that-behave).

### Hidden windows stay hidden

Alpha keeps hidden windows from flickering at the edge of a neighbouring monitor. It also covers the visible sliver of each hidden window so apps can reduce drawing while off screen. [More](docs/features.md#hidden-windows-stay-hidden).

### Windows stay put across a restart

Alpha remembers the layout of windows that stay open while you restart AeroSpace. It can restore the tile arrangement and each monitor’s visible workspace. `restore-layout-on-startup = false` turns it off. [More](docs/features.md#windows-stay-put-across-a-restart).

### A native focused-window border

AeroSpace draws the focused-window highlight itself and keeps it on the window while you drag or resize. It replaces JankyBorders and is off by default. [More](docs/features.md#a-native-focused-window-border).

### Events for workspace bars

`aerospace subscribe` gains `window-closed` and `window-moved`, so a bar can follow windows without polling. [More](docs/features.md#events-for-workspace-bars).

## Upstream fixes included

Alpha combines fixes from upstream releases with selected pull requests. Credit belongs to their authors.

- **Focus:** the right window gets focus across monitors, focus returns to where it was after a dialog or a Touch ID prompt closes, and a cancelled focus request cannot steal focus from a newer one.
- **Monitors and workspaces:** no crash while displays are reconfigured, and an app with windows on two monitors no longer pulls a hidden workspace into view.
- **Window detection:** apps that hang or answer slowly are not taken for closed, apps that macOS 27 reports without a process id are managed, Finder's Quick Look opens as a popup, and a new window is not mistaken for a native tab.
- **Performance:** no resize loop with apps that refuse a frame, no refresh loop from a hidden window, and no graphics-memory spike from the menu bar label.
- **Commands:** `move` wraps around monitors and moves floating windows, `join-with` handles containers, and `balance-sizes` resets the closed-windows cache.

The [upstream fixes](docs/upstream-fixes.md) page links the original work and describes Alpha’s adaptations.

## Releases

[AeroSpace Alpha 2.5.4](https://github.com/JasonBates/AeroSpace-Alpha/releases/tag/v2.5.4) stops Alpha cycling between two workspaces after you pull a browser tab out into its own window and move it to another workspace. [Read the 2.5.4 release notes](docs/releases/2.5.4.md).

[AeroSpace Alpha 2.5.3](https://github.com/JasonBates/AeroSpace-Alpha/releases/tag/v2.5.3) moves unpinned workspaces to the main display when you dock a laptop. [Read the 2.5.3 release notes](docs/releases/2.5.3.md).

[AeroSpace Alpha 2.5.2](https://github.com/JasonBates/AeroSpace-Alpha/releases/tag/v2.5.2) restores the focused-window border if it disappears when you leave a full-screen app. [Read the 2.5.2 release notes](docs/releases/2.5.2.md).

[AeroSpace Alpha 2.5.1](https://github.com/JasonBates/AeroSpace-Alpha/releases/tag/v2.5.1) fixes a crash when a display is unplugged while workspaces are pinned to monitors. [Read the 2.5.1 release notes](docs/releases/2.5.1.md).

[AeroSpace Alpha 2.5](https://github.com/JasonBates/AeroSpace-Alpha/releases/tag/v2.5) keeps native macOS tab groups on their own monitor when you click, tear off or join tabs, and adds a Homebrew install. [Read the 2.5 release notes](docs/releases/2.5.md).

[AeroSpace Alpha 2.4](https://github.com/JasonBates/AeroSpace-Alpha/releases/tag/v2.4) improves keyboard focus across displays, remembers where workspaces belong when a monitor reconnects and skips unnecessary redraws in Focus Mode. You can also set a different border width on each display. [Read the 2.4 release notes](docs/releases/2.4.md).

[AeroSpace Alpha 2.3](https://github.com/JasonBates/AeroSpace-Alpha/releases/tag/v2.3) returns a window restored from the Dock to the screen it left, even when its workspace is gone. It builds on 2.2, which made everyday shortcuts faster, brought windows from other displays into Focus Mode and remembers more of your layout after a restart. Read the release notes for [2.3](docs/releases/2.3.md) and [2.2](docs/releases/2.2.md).

Release notes for published builds include [1.3](docs/releases/1.3.md), [1.2](docs/releases/1.2.md), [1.1](docs/releases/1.1.md), [1.0](docs/releases/1.0.md), [0.8](docs/releases/0.8.md). The [build notes](docs/personal-build.md) say how to build `main` yourself.

## Things to know

- **Releases are not on a schedule.** A new one appears when there is something worth shipping. Discussions, issues and pull requests are open; I read them, but cannot promise a quick answer.
- **It tracks upstream.** Alpha 2.5 includes [v0.22.2-Beta](https://github.com/nikitabobko/AeroSpace/releases/tag/v0.22.2-Beta) and subsequent changes through [`1bca9751`](https://github.com/nikitabobko/AeroSpace/commit/1bca9751). The [build notes](docs/personal-build.md#after-merging-upstream) describe how upstream changes are merged.
- **Cross-monitor focus uses private macOS functions.** If either SkyLight function is missing, Alpha uses standard AeroSpace focus for the session. If a call fails, Alpha falls back for that request. After three consecutive failures it uses standard focus until you restart Alpha.
- **The config is not backward compatible.** Stock AeroSpace rejects `single-window-width-rules` and the other new keys. Remove them before going back to a stock build.
- **Building:** releases are produced on my Mac by `script/release.sh`, which tests, builds, signs, notarizes and publishes a given version. Locally, `./build-personal-release.sh` produces a signed app and CLI from a clean working tree; it reads the signing identity from `~/.config/aerospace/env` (see `personal-build.env.example`). Details in the [build notes](docs/personal-build.md).

## Credit

AeroSpace is by [Nikita Bobko](https://github.com/nikitabobko) and its contributors, MIT licensed. The upstream fixes above are the work of their respective authors. The documentation for everything not listed on this page is [upstream's](https://nikitabobko.github.io/AeroSpace/guide).
