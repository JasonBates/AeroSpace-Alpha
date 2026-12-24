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
switching has no click evidence.

## Live validation, 24 December 2026

A script drove Finder and TextEdit with simulated clicks and drags on three
displays, comparing where macOS showed each window with Alpha's model after
almost every action. Alpha 2.4 moved a merged group between displays when its
tabs were clicked. The experiment kept it in place. Testing also found, and
2.5 fixes:

- a swap into a container waiting to be flattened, which debug builds reject;
- a dropped tab left out of its tile when Finder's drop animation ended after
  Alpha's frame write;
- a merged tab torn off on the group's own display, which returned to the
  display it came from;
- a tab clicked while another app was active, because the click was credited to
  the app that had been active.

The final build passed 21 scenarios and eight random sequences of up to 60
actions.

Finder sometimes ends a simulated drag early and places the window near its
start, with Alpha disabled too. Compare Alpha with where the app placed the
window, not with the release point.

Keyboard switching and tabs merged from a hidden workspace can still move the
group. Neither has reliable evidence yet that both windows share one group.
