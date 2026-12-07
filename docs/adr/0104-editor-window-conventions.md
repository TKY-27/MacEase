# ADR 0104: Editor window conventions

Date: 2026-12-07
Status: Accepted

## Context

The cycle 2 UX audit (2026-12-07) found that the photo and video editor did
not behave like a Mac editing window. Escape walked down the Markup ladder
(deselect, hide the ruler, return to Select) and then closed the window; the
close button and Cancel also closed it without a question, so every
adjustment, crop and drawing could be lost by a few key presses. Nothing set
the window's edited state.

## Decision

### Unsaved edits

- The model compares the session with a snapshot of what is on disk: the
  values when the editor became ready (so a prefilled compression-retry range
  or a set of joined videos opens unchanged), replaced after a fully successful
  save and pruned of photos a partial save wrote. Every edit kind counts,
  including Copy Edits; Undo back to the snapshot and Reset All Edits do not.
- The window's `isDocumentEdited` follows this state, giving the standard dot
  in the close button.
- Closing the window, Cancel, Command-W and Quit ask with the standard sheet:
  Save, Cancel and Don't Save (Command-D). Save is the same new-file save as
  Return; a failed save keeps the window open, and Cancel during Quit cancels
  quitting. An unedited session closes at once. A running save closes without
  asking, because closing never cancels a save (section 8.1.1).
- Escape never closes the editor. It cancels the innermost thing only: the
  in-place text edit, an active crop or Markup pointer drag (restoring the
  values from before the drag and ignoring the rest of it), the selected
  Markup item, the ruler, then a non-Select tool; after that it does nothing.
  Popovers keep their own Escape. Other feature panels keep Escape as Cancel.

Japanese follows macOS wording: 保存, 保存しない, キャンセル.

### Inspector

- The inspector stays for Adjust, Styles and Crop: popovers would close in
  the middle of slider work. It is SwiftUI's `inspector(isPresented:)` with a
  260–380 point column (ideal 300), which fits the existing layout and gives
  dragging to resize. A toolbar toggle with the system `sidebar.trailing`
  symbol and Option-Command-I hides it; the choice lives in the editor model,
  so it lasts for the window and survives tool changes.
- Photo Markup still has no inspector. The column and the canvas animate
  together with a 0.3 s critically damped curve; Reduce Motion makes the change
  instant.
- Compare with Original uses `circle.lefthalf.filled`, so it no longer looks
  like a pane toggle next to the inspector button. Japanese: 元の画像と比較,
  インスペクタを表示 and インスペクタを非表示.

## Consequences

- `FeatureWindowHost` takes an optional editing session. Only the editor
  passes one; its decision is a pure function covered by tests.
- The sheet's buttons, the edited dot and Escape are tested in the app test
  host with a real window. Quitting from the menu bar was not automated.
