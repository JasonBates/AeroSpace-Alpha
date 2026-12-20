# Native tabs across displays, 20 December 2026

[Ka Ho Tam’s Alpha PR #4](https://github.com/JasonBates/AeroSpace-Alpha/pull/4)
covers tab clicks, merging and dragging. Alpha 2.4 already holds the previous
tile through a click that ends during a window-list read (`6a8f2b24`). This
experiment adapts the remaining changes from `fb922a0a` to the current
window identity and cancellation code. It is separate from the performance
changes in Alpha.

## What the tests showed

The first port (`5ebb4140`) could recheck every window of an app when one
window opened or closed after a click. It could move parked windows, trust
a frame that had since been replaced, or swap the layout type of mixed
floating and tiled tabs. The narrower experiment keeps the following checks.

- A known tab can take the previous tab’s place after a recent click in the
  same app. Both must have compatible window attributes and layout types,
  and the disappearing tab must still exist. A destroyed window follows
  the ordinary close path. Parked and hidden workspaces are excluded.
- A dragged tab can disappear during the press and return on another
  monitor. A previously unlisted background tab can also appear as a single
  new window. In that case, the press and release must span displays and
  the new frame must agree with the drop display.
- Keep explicit launch placement and window rules in control. Reject outdated
  geometry, interrupted gestures and incomplete window lists. Avoid changing
  placement for an ordinary open or close after a click.

## What remains uncertain

The window attributes describe a window type. Two independent Finder windows
can have identical attributes. A click within the same app followed by a close
can still resemble a swap if macOS reports the source as temporarily invisible
before it confirms destruction. The two-second gesture window is a heuristic.
Mixed floating and tiled groups deliberately skip the slot swap. Keyboard-only
switching has no click evidence. A drop may also be missed when Finder was in
the background at mouse-down.

## Live validation before adoption

The automated checks simulate window lists and geometry. Repeat these in Finder
with two and three displays, in both tiles and accordion layouts.

1. Merge windows from different displays, then click through every tab. Check
   the group’s position, neighbouring tile order and whether the menu action
   takes an extra click to settle.
2. Tear off selected and background tabs, drop them on each display, then
   drag them into another group. Repeat with Finder initially inactive.
3. Switch tabs from the keyboard. Close an independent window immediately
   after a click. Check focus and neighbouring tiles on every display.
4. Repeat with floating and tiled windows in one group, a hidden workspace
   and a window that has an explicit launch destination.
