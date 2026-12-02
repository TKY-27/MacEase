# ADR 0088: Reserve a pane in Finder's footprint

Date: 2026-12-03
Status: Accepted. Supersedes the placement and following parts of ADR 0072.

## Context

A wide Finder window pushed the preview over files. During a drag the tracker
waited 30 ms before matching Accessibility and WindowServer bounds again.
The two snapshots could disagree, causing the preview to disappear. The Quick
Look experiments in docs/spikes.md established the need for a host window.

## Decision

Use Accessibility to reserve horizontal space in Finder. Place the panel
beside the resulting frame. Keep the outer edges fixed when resizing the split.
Below a 600-point file-list and sidebar allowance, use adjacent screen space
and move Finder only as far as needed. Keep the full-screen overlay.

Resolve the WindowServer ID on attachment and follow its public bounds with a
screen display link during motion. Use the same sample for the storage bar.
Stop the link after the drag and a short idle interval. Keep lifecycle and
visibility notifications. Remove the bounds rematch and animation from motion.

## Consequences

A normal detach returns the reserved width at the window's current location.
Resizing Finder independently relinquishes the previous size. A force quit can
leave Finder at its last size. Cross-process window movement is sampled and
depends on main-run-loop scheduling. The two-process measurement in
docs/spikes.md covers the tracking loop. End-to-end Finder validation requires
an Accessibility-trusted build. The design uses public APIs and existing
permissions.
