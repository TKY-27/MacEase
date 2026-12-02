# ADR 0087: Remove Cut and Move Here

Date: 2026-12-03
Status: Accepted

## Context

ADR 0080 added Cut and Move Here as Finder commands. The owner decided these
commands are no longer wanted. This supersedes the Cut and Move Here portion
of ADR 0080.

## Decision

Remove the Finder commands, their cut state and pasteboard polling, and the
`files.move` operation. Keep its ID as a history-only value, following the
`text.edit` removal in ADR 0072. Use the existing Rename and Derived undo
paths for past moves.

## Consequences

Finder menus and their settings omit both commands. Saved arrangements drop
the retired groups when resolved. Existing move records still display as
**Move Items** and can be undone under the existing history rules. New File,
Copy Path, Open Terminal Here, Finder Preview and yt-dlp… remain available.
