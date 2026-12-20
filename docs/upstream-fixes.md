# Upstream fixes included in AeroSpace Alpha

Selected upstream pull requests included, adapted where noted. Credit belongs to their authors. Native-tab identity in v0.8 comes from Nikita Bobko's newer upstream `main` work; Alpha's earlier adaptation of #2225 has been retired.

| PR | Fixes |
|---|---|
| [#2179](https://github.com/nikitabobko/AeroSpace/pull/2179) and [#2399](https://github.com/nikitabobko/AeroSpace/pull/2399) | Target the requested window across monitors. Alpha 2.4 extends the existing guarded call to multi-window apps with separate Spaces turned off. It omits the extra 40 ms handoff in #2399. |
| [#2389](https://github.com/nikitabobko/AeroSpace/pull/2389) | Restore keyboard focus if closing a window sent focus to the same app on another workspace. |
| [#2481](https://github.com/nikitabobko/AeroSpace/pull/2481) | Reuse the width from the initial window frame when hiding a window in the bottom-left corner. Read the current width on later moves. |
| [#2482](https://github.com/nikitabobko/AeroSpace/pull/2482) | Overlap window reads when hiding a workspace only if several apps need to respond. Preserve the order within each app and recheck workspace ownership before moving a window. |
| [#2484](https://github.com/nikitabobko/AeroSpace/pull/2484) | Skip the early layout when activating an already visible, settled tile. Keep it when a workspace has just become visible, focus is uncertain or a fullscreen tile needs to move. |
| [#2464](https://github.com/nikitabobko/AeroSpace/pull/2464) | Skip macOS popups such as desktop widgets when restoring windows on quit. |
| [#2174](https://github.com/nikitabobko/AeroSpace/pull/2174) | A window returns to its place in the layout after macOS native full screen. |
| [#2201](https://github.com/nikitabobko/AeroSpace/pull/2201) | Focus is restored after a transient dialog closes. |
| [#2348](https://github.com/nikitabobko/AeroSpace/pull/2348) | When a floating window such as a Touch ID or 1Password prompt closes, focus returns to the window used before it rather than the first window of the workspace ([discussion #2200](https://github.com/nikitabobko/AeroSpace/discussions/2200)). Complements #2201. |
| [#2299](https://github.com/nikitabobko/AeroSpace/pull/2299) | A cancelled focus request no longer steals focus from a newer one. |
| [#2220](https://github.com/nikitabobko/AeroSpace/pull/2220) | A window made floating by `on-window-detected` no longer stays at its tile position. |
| [#2281](https://github.com/nikitabobko/AeroSpace/pull/2281) | No `focus` crash when a floating window moves or closes during the command. |
| [#2232](https://github.com/nikitabobko/AeroSpace/pull/2232) | No crash while displays are being reconfigured. |
| [#2317](https://github.com/nikitabobko/AeroSpace/pull/2317) | The windows of an app that hangs or is too busy to answer Accessibility requests are no longer treated as closed ([#1216](https://github.com/nikitabobko/AeroSpace/issues/1216)). Adapted to the current window identity model. |
| [#2326](https://github.com/nikitabobko/AeroSpace/pull/2326) | When an app does not answer the window enumeration in time, as under load after boot, the refresh is retried with backoff instead of leaving its windows undetected ([#1615](https://github.com/nikitabobko/AeroSpace/issues/1615)). Ported by hand onto #2317. |
| [#2280](https://github.com/nikitabobko/AeroSpace/pull/2280) | Activating an app with windows on two monitors no longer pulls a hidden workspace onto the other monitor. Narrowed here: the off-screen window is ignored only while the app has a window on a visible workspace, so Cmd-Tab, Dock and notification clicks to an app on a hidden workspace still bring it up. |
| [#2316](https://github.com/nikitabobko/AeroSpace/pull/2316) | Apps that macOS 27 reports with process id -1, such as Xcode 27 Device Hub and Java apps launched through a script, are detected and managed ([discussion #2270](https://github.com/nikitabobko/AeroSpace/discussions/2270)). Adapted to the current window identity model. |
| [#2167](https://github.com/nikitabobko/AeroSpace/pull/2167) | A window's frame is written only when the layout changed it, which ends the resize loop with apps that refuse the imposed frame (Xcode 27 Device Hub) and spares AX traffic. |
| [#2310](https://github.com/nikitabobko/AeroSpace/pull/2310) | `balance-sizes` resets the closed-windows cache. |
| [#2319](https://github.com/nikitabobko/AeroSpace/pull/2319) | `move` can wrap around all monitors ([discussion #2301](https://github.com/nikitabobko/AeroSpace/discussions/2301)). |
| [#2248](https://github.com/nikitabobko/AeroSpace/pull/2248) | `move` moves floating windows ([#1417](https://github.com/nikitabobko/AeroSpace/issues/1417)). |
| [#2107](https://github.com/nikitabobko/AeroSpace/pull/2107) | Native focused-window border, off by default. Reworked here to read frames from the WindowServer and follow the mouse. |
| [#2410](https://github.com/nikitabobko/AeroSpace/pull/2410) | A window on a hidden workspace whose app reports a move on every position write no longer keeps AeroSpace refreshing in a loop with a CPU core pinned ([discussion #2407](https://github.com/nikitabobko/AeroSpace/discussions/2407)). |
| [#2411](https://github.com/nikitabobko/AeroSpace/pull/2411) | The menu bar label is redrawn only when its text or workspaces change, and through a bitmap context, which ends the graphics-memory spike on every refresh ([discussion #2412](https://github.com/nikitabobko/AeroSpace/discussions/2412)). |

Fixes taken from upstream `main` ahead of the next full merge, in v1.2: the window-level fetch that left waiting callers suspended (`0d498deb`, `7a3f2e34`), `join-with` towards a container (`9bb23237`, [#1485](https://github.com/nikitabobko/AeroSpace/issues/1485)), Finder Quick Look as a popup (`056676ab`, [#2234](https://github.com/nikitabobko/AeroSpace/issues/2234)), and matching window fingerprints before a native tab swap (`3f561870`, [discussion #2414](https://github.com/nikitabobko/AeroSpace/discussions/2414)), ported by hand onto Alpha's heuristic.

The Accessibility timeout series from upstream `main` (8 December 2026): an app that doesn't answer in time no longer gets its windows closed, floated as dialogs, filed on the wrong workspace or given a bogus native tab fingerprint; the decision waits for a later refresh. Once startup has detected the windows and restored the saved layout, Accessibility requests wait at most 1 second instead of 6 (`613ce915`, `ee3ef3f2`, `2a0035f5`, `ee90359d`, `110d92ce`). Ported by hand onto Alpha's handling of unresponsive apps (#2317, #2326), with the same rule applied to launch placement, the focused window, native fullscreen and minimize, and the learned minimum window size.
