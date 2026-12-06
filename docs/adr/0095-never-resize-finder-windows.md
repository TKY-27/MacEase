# ADR 0095: Never resize Finder windows

Date: 2026-12-07
Status: Accepted. Supersedes the Finder reservation of ADR 0088.

## Context

ADR 0088 narrowed Finder through Accessibility to make room for the preview
and gave the width back when the preview turned off. Returning the width meant
remembering a debt across Accessibility writes Finder could round or refuse,
MacEase quits and relaunches, display changes, native full screen and several
windows. Two rounds of fixes kept a record of each window in user defaults,
saved before every write and settled by Finder's report. Each round was sent
back by an independent review with new failure paths:

- a partial restore deleted the record, so the rest of the width was lost;
- the record could be lost between its two saves;
- after a relaunch, the restore snapped back a window the user had moved;
- a restore could be wider than the smaller display Finder now sat on;
- a window parked in full screen was not watched;
- the full-screen watch made synchronous Accessibility calls on the main
  thread every second.

Every one of these disappears if MacEase never writes to Finder. The owner
decided on 2026-12-07 that MacEase must never resize or move Finder windows.

## Decision

Finder Preview only reads Finder: Accessibility follows the focused window
and WindowServer supplies its frame, as in ADR 0088. Nothing in MacEase sets
an Accessibility attribute or performs an action on another app's element. A
test scans every product source for those calls, for window-server calls that
move windows and for scripting addressed to Finder that sets a window's
bounds, position or size.

One pure function, `FinderPreviewGeometry.placement`, places the pane from
Finder's frame, the chosen display's visible frame, the preferred width and
the side the pane is on. The pane sits beside Finder, flush and on its
current side, when that side has room on the visible frame; otherwise on the
other side if that has room, right first; otherwise over Finder's right edge,
clamped inside the visible frame. Its height is Finder's height cut to the
visible frame, and with no vertical overlap the pane hides. Native full screen
has no room on either side, so it takes the overlay without reading
`AXFullScreen`. Dragging the edge away from Finder changes the width; a pane
beside Finder stops at the screen edge so a drag never flips sides.

Thresholds have hysteresis so a slow drag across one changes placement once.
A pane over Finder moves beside it only when that side has 8 points of room
beyond the visible frame's edge, and `FinderPreviewGeometry.display` picks
the display with the largest share of Finder, counting the current display as
8 points larger on every side. 8 points is several times the sub-point
rounding and hand jitter of a slow drag, yet a deliberate move clears it at
once.

The user-defaults key of the unreleased records is removed at launch and never
read.

## Consequences

Finder's frame is always the user's, so nothing is owed, saved, restored or
watched, and no failure, quit or relaunch can leave Finder narrower. On a
crowded screen the preview covers the right part of Finder's file list or
inspector instead of making room; moving or narrowing Finder brings it back
beside the window. The divider no longer trades width with Finder. Ordering
above a new Finder window has failed before (docs/spikes.md), and over Finder
that would hide the pane's close button, so while Finder is frontmost the
selection poll checks the window order and reorders a pane over Finder only
when it is behind Finder's window. The window-server ordering itself still
needs checking on a real Mac.
