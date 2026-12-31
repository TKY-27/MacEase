# ADR 0124. Restoring Finder windows and keeping analyzed downloads

Date: 2026-12-31

Status: Accepted

## Context

Finder can finish rearranging windows after the first activation notification.
A checked preview command may refer to a hidden pane or a collapsed tab.
A separate shadow and two missing corners expose the joint with Finder.
The download field used to double as the record of a completed submission.
Typing over it discarded the user's work.

## Decision

Use the menu bar command to reveal a hidden pane, expand a tab or turn off
a pane already in front. Keep the explicit Finder Show and Hide commands.
Recheck the window order once as Finder returns. Keep the direct-click and
context-menu behavior from ADR 0117. Activity and Diagnostics stay outside
the set of windows that follow Finder.

Use a system background and a single divider on the file-list side. A
transparent child window attached to the exterior pane paints only Finder's
missing corners. It ignores mouse input. This preserves Finder's geometry
and avoids tinting its sidebar (see the [docking measurements](../spikes.md#docking-against-real-finder-2026-12-03)).
Keep glass on the small tab. Release preview content on collapse and let
the storage bar continue its independent work.

Treat the URL field as a draft. Append accepted links to the existing
window queue and clear the draft. Keep Return for analysis, confirmation of
a name edit or starting checked downloads, according to focus and content.
Row removal and successful handoff to the download engine share bookkeeping.

## Consequences

The menu-bar checkmark still records the saved preference. Bringing a pane
back can activate Finder. The pane and Finder remain separate windows, so
fast motion can still reveal a small offset. Closing a download window
discards pending rows and leaves submitted jobs running.
