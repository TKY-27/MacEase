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

### Unsaved edits, closing and quitting

Two earlier designs chained close requests: a close or quit made during a save
was held and replayed, and Quit asked each edited window in turn. Review found
interleavings that lost work in both (Don't Save for one window then Cancel for
the next left the first closed; a frame snap still in flight read as unedited;
a late Markup range end was dropped by the save lock; a joined video whose save
failed closed; `.terminateLater` waited forever on a save that never ended).
This design replaces the chain with one that holds no deferred work.

- One function, the editor's `closeReadiness`, answers whether a window may
  close now: `saving` while a save runs or settles input before its job;
  `pending` while edits are still arriving (trim, Markup range and split frame
  snaps, music loading, adding videos, reversing); `needsSaving` when what
  saving would write differs from the last save, when the output must be
  written though nothing was edited (joined videos, a prefilled range, until a
  save writes them), or when a typed number or in-place text is invalid;
  otherwise `closable`. Both sides of the comparison are taken as they would be
  written, so identity photo edits, a style intensity without a style and both
  flips with a half turn do not count. Auto Enhance is an edit the moment it is
  switched on; its analysis only previews it, so nothing waits for it.
- Typed values and in-place text already reach the model on every keystroke.
  Before asking, the host accepts an input method's composition and reads the
  invalid fields; it never ends editing, because ending editing resets an
  invalid field and clears its flag.
- The host keeps one state per editor window on the main actor: idle, asking
  or saving. Closing (close button, Command-W, Cancel) while saving refuses and
  brings the window forward with its progress; while pending it waits, polling
  every 20 ms for at most two seconds, then decides again and treats edits that
  have still not landed as needing saving; a window needing saving gets the
  standard sheet. The sheet's answer is handled in the turn that ends the
  sheet: Save runs the toolbar's `saveEdits` (which settles input, snaps and
  music first) and closes only when it reports success and the window is then
  closable; failure or cancellation returns to idle with the reason shown.
  Don't Save closes at once, Cancel returns to idle, and another close request
  while asking only brings the sheet forward. Nothing is queued or replayed.
- Quit (menu, Command-Q, Dock, logout) is decided synchronously in
  `applicationShouldTerminate`. With no editor asking, saving, pending or
  needing saving it proceeds to the existing history flush. Otherwise it
  returns `.terminateCancel` at once and, on the next turn, shows one
  app-modal alert; a quit request while that alert is up is refused without a
  second one. Review Changes… brings each such editor forward to be closed
  through the sheet; Discard Changes closes every editor and calls
  `terminate` in the same main-actor turn; Cancel does nothing. While any
  editor is saving, Discard Changes is not offered and the text says a save is
  in progress, so a save is never abandoned by quitting.
- The saving state shows a Cancel Saving button (`xmark.circle.fill`) beside
  the progress, in the inspector foot or the viewer's status area. It cancels
  the batch through `JobCenter.cancel`; the save then reports cancellation and
  the editor returns to idle with its edits. The editor disables its workspace
  while saving, so the button re-enables itself through the environment.
- The window's `isDocumentEdited` is true whenever `closeReadiness` is not
  `closable`, giving the standard dot in the close button.
- A pure reducer was considered for testing and rejected: it would have added
  a state machine and an effect interpreter without deleting more than it
  added. The real host is tested instead, with fake editors driven by a seeded
  property test.

The sheet uses AppKit's document wording, read from
`/System/Library/Frameworks/AppKit.framework/Resources/Document.loctable` on
macOS 27.2 (2026-12-07): "Do you want to save the changes made to the
document “%@”?" / 「書類“%@”に加えた変更を保存しますか?」 and "Your changes will be
lost if you don’t save them." / 「保存しないと、変更内容は失われます。」. Buttons
follow the same table: 保存, 保存しない, キャンセル. A session of several files uses
the window title as the name.

The quit alert uses NSDocumentController's strings from the same table, read
the same day: "You have %1$@ %2$@ documents with unsaved changes. Do you want
to review these changes before quitting?" / 「変更内容を保存していない%1$@個の%2$@書類が
あります。終了する前にこれらの変更内容を確認しますか?」 with the count and "MacEase",
"If you don’t review your documents, all your changes will be lost." /
「書類を確認しないと、すべての変更内容が失われます。」, "Review Changes…" / 変更内容を確認…
and "Discard Changes" / 変更内容を破棄. AppKit's button is "Discard Changes", not
"Discard Changes and Quit", so the alert follows it. The table has no singular
form; the English one-editor variant says "document" and is MacEase's own, as
is the saving text "A save is in progress. Quit again when it finishes." /
「保存中です。完了してから、もう一度終了してください。」.

### Escape

- Escape never closes the editor. It cancels the innermost thing only: the
  in-place text edit, an active crop or Markup pointer drag (restoring the
  values and the whole Undo and Redo history from before the drag and
  ignoring the rest of it), the selected
  Markup item, the ruler, then a non-Select tool; after that it does nothing.
  Popovers keep their own Escape. Other feature panels keep Escape as Cancel.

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

### Menus and shortcuts

- MacEase is an agent (`LSUIElement`), so it had no visible menu bar and Edit ▸
  Undo was greyed out while Command-Z worked through a key monitor. While an
  editor window is open the app becomes a regular app (Dock icon, menu bar,
  Command-Tab) and returns to an agent when the last editor closes. The host
  decides from the number of editor windows still open or still cleaning up
  (`activationPolicy(openEditors:)`), promotes before activating the new
  window, demotes only from the last cleanup, so a vetoed close or an editor
  opened while another closes never flips the policy, and logs a switch that
  `setActivationPolicy` refuses.
- Commands are one table, `EditorCommand`, read by the menu bar and the key
  monitor. A responder inserted between the editor's hosting controller and
  its window answers `undo:`, `redo:`, `delete:` and the View and Image items,
  so text fields keep their own Undo and items enable, check and retitle with
  the model.
- Keys follow
  [Keyboard shortcuts in Photos on Mac](https://support.apple.com/guide/photos/keyboard-shortcuts-and-gestures-pht9b4411b24/mac)
  (read 2026-12-07) where it defines one:

| Command | Key | Source |
|---|---|---|
| Adjust, Styles, Crop | A, S, C | Photos |
| Compare with Original | hold M (ends when the window or app resigns) | Photos |
| Actual Size (toggle with the previous level) | Z | Photos |
| Zoom In, Zoom Out | Command-plus, Command-minus | Photos |
| Zoom to Fit | Command-0 | kept from SPEC 8.1.1 |
| Rotate Left, Rotate Right | Command-R, Option-Command-R | Photos |
| Auto Enhance | Command-E | Photos |
| Previous, Next Photo | Left, Right Arrow | Photos |
| Show/Hide Inspector | Option-Command-I | this ADR |
| Undo, Redo | Command-Z, Shift-Command-Z | Photos |

- Collisions, resolved: Markup tools keep V, P, H, N, E, X, R and T, and no
  plain command uses them. Photos' F (filters) and R (clean up) have no
  counterpart and are not adopted. In video, C keeps selecting the segment
  under the playhead, so the Crop item shows no key there. Arrows nudge a
  selected Markup item and step frames in video, and Crop keeps them; only
  otherwise do they step photos. Preview's Command-0 is Actual Size, but the
  editor kept Command-0 for Zoom to Fit (SPEC 8.1.1) and gives Actual Size Z.
- Video Split (Command-B) and Freeze Frame (Option-F) sit in Edit, as in Final
  Cut Pro; Save Frame (Shift-Command-S) and a Markup Tools submenu (the
  palette's tool letters, Ruler R and Text T) sit in Image. They are rows of
  the same `EditorCommand` table, so the monitor and the menu run one path.
- Plain-key items and the monitor share `focusOwnsPlainKeys`: a text view,
  any focused control or the palette keeps plain and Shift keys. The menu
  finds the editor window through its own responder chain.

### Small fixes

- Rendering flips after rotating, so a quarter turn swaps the flip axes and a
  flip mirrors the crop and negates straightening. Rotate Left or Right after
  a single flip turned the picture the other way from its crop (Rotate Right
  had this before this ADR). A seeded property test compares random sequences
  with the same moves on a reference grid of cells.

- Arrow keys move a selected Markup item by one output pixel (ten with
  Shift) instead of 1% and 10% of the image, and key repeats of a held arrow
  share one Undo step. Crop's own arrow keys are unchanged.
- Palette tools respond on pointer-down: pressing scales to 96% at once and
  springs back critically damped; hovering lifts a silhouette 2 points or
  gives a symbol a 6% fill (15% with Increase Contrast). Reduce Motion
  replaces the lift and scale with the fill and a dimmed press. The selected
  tool that opens options on its next click shows a small upward chevron and
  says so in its tooltip.
- Crop handles use the system frame-resize pointers and the selection the
  grab pointers; the thirds grid appears only while dragging, as in Photos.
- The drawing limit and the reason a save makes a new file sit in a status
  area at the leading end of the bar under the viewer (beside the video clock
  for video) in secondary information style, not as red capsules over the
  image. While the inspector is hidden, save progress (bar and "Saving…") and
  save problems use the same area instead of a capsule over the viewer. The limit reads "Drawing limit reached. Erase or delete a drawing to
  draw more."

## Consequences

- `FeatureWindowHost` takes an optional editing session. Only the editor
  passes one: its file name, `closeReadiness`, the toolbar save and its menu
  responder.
- The reviewer's five interleavings are tests through real hosted windows. A
  seeded property test drives one to three windows with fake editors through
  random edits, frame snaps, saves that succeed, fail or are cancelled, close
  and quit requests and every sheet and alert answer, and checks that no
  window closes while it needs saving, is pending or is saving unless the user
  answered Don't Save or Discard after its last edit, that Quit is never
  allowed over such a window, and that the user can always quit in the end.
- The sheet's buttons, the edited dot and Escape are tested in the app test
  host with a real window. The quit alert's `runModal` and quitting from the
  menu bar, Dock or logout were not automated; the alert's content and every
  answer are tested directly.
- Menu enabling, titles, checkmarks and the responder chain are tested
  directly; opening the real menu bar and choosing items with the pointer was
  not automated. The Dock icon appears while an editor is open.
