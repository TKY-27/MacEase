# ADR 0121. Finder search and saved workflows

Date: 2026-12-31
Status: Accepted

## Context

Finder already delivers a selection to the MacEase service. A second global
shortcut could compete with another utility. Undo history records committed
files and does not describe all the parameters that produced them. A previous
approval to discard streams or a password must never apply to a new selection.

## Decision

Use the system Services shortcut and a menu bar entry for Quick Search. Use
the service pasteboard for a service request. For requests from the menu bar,
read Finder only after the user asks and verify the window and selection again
before starting work. Keep the normal operation catalog and its applicability
checks. Require explicit confirmation for in-place extraction from search.

Retain reusable operation parameters in memory alongside the recent batch ID.
Restrict this to known media and PDF operations and saved workflows. A repeated
operation must still be enabled, and every new input must match. Never retain
the old input list, file identities, password or stream consent for replay.

Offer named media exports and organization with sequential renaming. Use
one existing media export plan or a reviewed set of organization moves.
Keep the job engine, FileCommitter, collision handling and Undo. The retired
finishing recipe format in ADR 0094 stays retired.

Transfer a versioned allowlist of preferences and edited presets. Validate
the entire file before replacing settings. Exclude credentials, folder grants,
watchers, paths to apps, recent jobs and destructive save or deletion choices.

## Consequences

Users assign their own shortcut. Development copies continue to omit the
service. Restarting MacEase clears repeat actions. Saved workflows survive.
A video comparison estimates size from an opening sample of up to three
seconds. Complex scenes later in the video can change the eventual size.
