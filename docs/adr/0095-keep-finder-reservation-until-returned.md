# ADR 0095: Keep Finder's reservation until it is returned

Date: 2026-12-07
Status: Accepted. Supersedes the restoration consequences of ADR 0088.

## Context

The tracker held Finder's original frame only in memory and dropped it after
any restore attempt. Losing Accessibility, a refused position write or native
full screen discarded the only record of the space MacEase took, and the next
attachment narrowed the already narrowed window again. Restoration also
required an unchanged size, so a height-only resize forfeited the width.

## Decision

Model the reservation as one value: Finder's process ID, the window's
WindowServer ID, the original frame, the frame Finder acknowledged and the
dock side. Restore only the width and the matching horizontal offset at the
window's current position and height; a width change by the user ends the
debt. Each Accessibility write updates the acknowledged frame only after it
succeeds. A reservation that cannot be returned is parked and saved in user
defaults. A tracker for the same Finder process adopts it for that window
instead of reserving again and returns it when the preview is off.

## Consequences

Revoking and regranting Accessibility, a crash or a forced reinstall no longer
compounds the reservation while Finder keeps the same process and window. A
parked reservation for a window MacEase never sees again stays unreturned until
Finder relaunches. Full-screen restoration waits until a tracker sees the
window in windowed mode; Finder's own stored windowed frame was not measured.
