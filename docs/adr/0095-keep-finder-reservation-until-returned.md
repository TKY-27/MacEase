# ADR 0095: Keep Finder's reservation until it is returned

Date: 2026-12-07
Status: Accepted. Supersedes the restoration consequences of ADR 0088.

## Context

The tracker held Finder's original frame only in memory and dropped it after
any restore attempt. Losing Accessibility, a refused position write or native
full screen discarded the only record of the space MacEase took, and the next
attachment narrowed the already narrowed window again. Restoration also
required an unchanged size, so a height-only resize forfeited the width.

A first fix saved the record, but only after the Accessibility writes, trusted
the frame it asked for over the one Finder accepted, erased the record before
writing a restore, restored to a width the current display could not show,
matched records by process ID and window number alone and left nothing to
return the width when tracking ended in full screen.

## Decision

Model the reservation as one value, `FinderPreviewGeometry.Reservation`:
Finder's process ID and launch date, the window's WindowServer ID, the
original frame, the last frame Finder reported, the dock side, the display's
visible frame and the write in progress, if any. No paths or titles are kept.
The value is saved in user defaults on every change. Its states:

| State | Record | Leaves by |
| --- | --- | --- |
| Reserve pending | `pending` holds the frame to write | Finder's report: accepted |
| Accepted | last reported frame, nothing pending | release; a user width change: abandoned |
| Parked | saved while no tracker follows the window | adoption by a tracker; window gone |
| Restore pending | `pending` holds the restore frame | report: restored if Finder's frame changed, else accepted and parked |
| Abandoned | original equals the reported frame | the next release deletes it |
| Restored or gone | deleted | |

`reserve` and `planned` enter reserve pending, `next(.releasing)` enters
restore pending and `next(.reported)` is the only way Finder's frame changes
the record. `commit` saves the pending write, writes size then position, reads
Finder's frame back even after a refusal and saves the settled record. A
record still pending when read back after a quit is settled against Finder's
current frame before it is used.

Restoring keeps the user's moves and height: the width returns at the window's
current position. When the current display differs from the recorded one, the
width and horizontal position stay within the current visible frame. Records
whose Finder process ID or launch date differ are ignored, and records for
windows missing from WindowServer are deleted when tracking starts. When
tracking stops with width still owed to a window in full screen, a one-second
check keeps that window and returns the width once it leaves full screen; the
check ends after that attempt, when the window closes, when Finder quits, when
Accessibility fails or when a new tracker starts.

## Consequences

A quit between a write and its report, a rounded or refused write, a refused
restore, revoking and regranting Accessibility and full screen no longer lose
or compound the reservation while Finder keeps the same run and window. A
parked reservation for a window MacEase does not follow again is returned only
when a tracker sees that window, and is dropped when the window closes or
Finder relaunches. A user move made between a quit mid-write and the next
launch is treated as part of that write. The full-screen check needs MacEase
to keep running; Finder's own stored windowed frame was not measured.
