# ADR 0120. Finder menu gestures and requested windows

Date: 2026-12-31
Status: Accepted

## Context

Finder Sync contributes commands after Finder decides to open its menu.
Recognizing a second press or a hold before that menu appears requires
delaying the first click. Other utilities may already use the same inputs.
Opening a background URL also leaves Finder active while AppKit considers
the host's activation request.

## Decision

Keep the passive focus monitor from ADR 0117. Add a separate Finder-only
right-button filter while either gesture is enabled. Put it at the end
of the tap chain. Check Accessibility off the event callback and read the
selection through the existing Finder reader. Return unclaimed events
to the same Finder process. Reuse the host catalog and request router.

Finder can omit extension menus in iCloud Drive even for registered folders
(ADR 0037). Gesture hit testing also accepts the file view’s background and
Finder’s desktop. Keep the desktop selection separate from any open window.
On macOS 27.2.1, Accessibility exposed empty icon-view space as an
`AXSectionList` under `IconView` or as the enclosing scroll area. Desktop
icons and the desktop selection were children of a separate `AXDesktop`
group. Unknown rows, sidebars and controls must not become folder targets.

For requested windows, ask for activation and explicitly order the window
forward while Finder is still active. Discard older click notifications.
Preserve normal window levels and the behavior of background jobs.

## Consequences

Matching single clicks wait for release and, with double-click enabled,
up to another 250 ms by default. The two thresholds are independent.
Six slots can be pinned by kind. A delayed action must match both the
original hit and the same Finder selection. In-place extraction always
requires another menu choice. A shifted wheel requires crossing its center
before a release can select a sector. Both gestures default to plain
right-click. Preserve saved Off and Option choices independently.
Another utility can still consume the same input earlier in the event chain.
Control-click remains available for the system menu.
