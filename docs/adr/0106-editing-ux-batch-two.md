# ADR 0106: Editing UX, second batch

Date: 2026-12-07
Status: Accepted

The Japanese term for redaction is superseded by
[ADR 0129](0129-four-interface-languages.md).

## Context

ADR 0104 made an open editor promote MacEase to a regular app. The app-hosted
test runner ("MacEase Tests") runs the same code, so every test that opened an
editor gave the test host a Dock icon and a menu bar and activated it, taking
focus from whatever the person using the Mac was doing; several test runs at
once left several icons. The cycle 2 UX audit (2026-12-07) also ranked the
editing improvements this ADR records, after those ADR 0104 shipped.

## Decision

### The test host stays out of the way

- `HostConfiguration.interactive` comes from the `MacEaseInteractive`
  Info.plist key, `YES` in Debug and Release and `NO` in `DebugTests`. Only an
  explicit `NO` (string or Boolean) makes the host non-interactive; a missing
  key or any other value means interactive, so a packaging mistake can never
  ship an app that will not come forward, and the key is not required for
  launch. Only an interactive host switches the activation policy or
  activates itself.
- Windows are ordered in through `HostConfiguration.present`, which activates
  an interactive host and puts a test host's window behind the desktop picture
  (one level below the desktop window). Sheets inherit the level. Moving the
  windows off every display was tried and rejected: AppKit pulls a titled
  window back on screen when it is ordered in and again when a sheet opens.
- The editor host still computes the policy it wants (`wantedActivationPolicy`)
  from open and closing editors; the tests check that decision and that the
  test host's real policy stays accessory.
- Tests that order their own windows in put them behind the desktop too and
  no longer call `NSApp.activate()`. Finder Preview's stand-in Finder windows
  already sit off every display and keep their levels, because those tests
  check ordering against the pane's real level.
- The same gate keeps the test host out of the menu bar: a non-interactive
  `StatusItemController` creates no `NSStatusItem`, both for the host's own
  launch and for the settings tests, which put real items in the menu bar of
  whoever ran them. The controller's decisions (`showsItem`, the menu it
  builds) are tested without an item.

### Markup items

- Selection becomes a set (`selectedOverlayIDs`). Handles, in-place text and
  the type-specific context items still need exactly one item; colour, size,
  opacity and redaction style apply to every selected item that has them, as
  one Undo step. Shift- and Command-click toggle an item, Select All takes the
  items shown at the viewed frame, and a selected group moves as one, stopping
  at the image edge together. A marquee was not added.
- Boxes, text and drawings show their outline when selected, but a line or
  arrow had only its two handles, so in a group it showed nothing. While
  several items are selected, each selected line or arrow shows hollow rings
  at its ends, the handles' size and halo but unfilled, because they cannot
  be dragged; one selected line keeps its filled handles.
- Cut, Copy and Paste answer the standard `cut:`, `copy:`, `paste:` and
  `selectAll:` actions from the editor's responder, so text fields keep their
  own. Duplicate is an `EditorCommand` (Command-D) listed after Paste.
- The pasteboard carries a JSON array of `EditMark` under
  `io.github.tky27.MacEase.markup-items`, fixed across Debug and Release so
  builds exchange items, and nothing else: no picture, file name or path.
  Paste treats the data as untrusted, validates every item and reports a
  failure instead of pasting part of it. Cut deletes only after
  `setData(_:forType:)` reports the write succeeded; a refused write keeps
  the items and shows Copy Path's existing "The clipboard could not be
  updated. Try again." in the editor's failure display. Items stay in normalized
  source-canvas coordinates, so another photo or video receives them at the
  same relative place.
- Placement follows Keynote: a paste or duplicate that would land exactly on
  an identical item moves 2% of the viewed image down and right (in screen
  directions under rotation and flips) until it covers nothing identical,
  turning back at the edge; otherwise it keeps the place. Repeated pastes
  cascade.
- Option-drag copies only after three points of travel, so an Option-click
  copies nothing; the copy and the move are one pointer drag and one Undo
  step. A copied redaction stays a redaction.
- A redaction may be moved, resized, cut, copied, duplicated, arranged,
  nudged or deleted only while the Select or Redact tool is active. With a
  drawing tool or the eraser, commands apply to the selection's other items;
  Select All and a click still select redactions and show them selected. The
  pen is for drawing, so Select All then Delete with it must not unmask a
  picture. The rule lives in the model (`toolReaches`), so menus, keys, the
  context menu, the inspector's delete button and VoiceOver actions follow it.
- Arrange keeps redactions under drawings, as rendering already does (ADR
  0101), by reordering drawings and redactions separately; Bring Forward and
  Send Backward pass the next item of the same kind. Keys come from
  [Keyboard shortcuts for Keynote on Mac](https://support.apple.com/guide/keynote/tanfde4a3e6d/mac)
  (read 2026-12-07): Bring to Front Shift-Command-F, Bring Forward
  Option-Shift-Command-F, Send Backward Option-Shift-Command-B, Send to Back
  Shift-Command-B, Duplicate Command-D or Option-drag, Shift-drag a handle to
  keep proportions. None collides with the editor's keys (Split stays
  Command-B, Save Frame Shift-Command-S). Japanese titles come from
  Freeform's `CRLMacMainMenu.loctable` on macOS 27.2: 配置, 最前面へ, 前面へ,
  背面へ, 最背面へ and 複製.
- Shift squares a redaction being dragged out and snaps endpoints to 45°,
  both in image pixels, and keeps the proportions of a box or drawing being
  resized from any handle (edges scale the other side around its centre).
  Rectangles and ellipses are inserted, not drawn, so a circle comes from an
  ellipse made round by hand; drawing shapes by drag is not in this batch.
- A paste, duplicate or Option-drag adds all its items or none. Passing 500
  items or the stroke point budget shows the existing "Up to 500 items." or
  drawing-limit text in the status area.

### Style previews

- Styles are a two-column grid of thumbnails, as Photos shows its filters.
  `PhotoEditorSource.thumbnail` renders a still of at most 1,024 pixels (the
  editor asks for 320) through the preview pipeline with the crop, rotation,
  Auto Enhance and redactions but without adjustments or drawings, always in
  SDR. It shrinks the preview's cached downscaled source when one is large
  enough and keeps its own small source, so the main preview's caches are not
  evicted. The app then applies the current adjustments with each style at
  full intensity in a `@concurrent` function with its own `CIContext`. Video
  takes the first frame of the selected segment, 320 pixels wide, from
  `VideoEditorSource.frames(at:width:edit:segmentID:)`, the renderer that
  applies redactions before anything else (ADR 0101), with the crop, rotation
  and redactions but no adjustments or drawings. The timeline strip's frames
  were used at first; they are unedited and sampled across the whole source,
  so a later segment showed the source's start and a fully redacted video
  showed its original picture.
- The subject of the tiles is the photo URL and its edit with style and
  intensity set aside, or the segment, the video edit without drawings or
  adjustments and the segment's adjustments with style set aside, so choosing
  a style or intensity renders nothing and adding, moving or deleting a
  redaction renders again. The last four subjects are cached (six 320×240
  RGBA8 tiles are about 1.8 MB), and `task(id:)` cancels a render whose
  subject changes. A failed render is logged and leaves plain tiles.
- When the subject changes, the old tiles disappear at once and the new ones
  fade in, so another picture's tiles never show, even during a fade.
- Measured on this Mac (Debug test host, 4000×3000 JPEG): 24–25 ms from
  opening Styles to all six tiles once the preview has rendered, 41 ms for the
  thumbnail from a freshly opened source, 10 ms after an adjustment; the main
  actor never waited more than 3.1 ms during the render. The process
  footprint did not grow (decode buffers were released during the run), so
  the cache bound above is the memory cost.

### Finder Preview header and overlap tab

- The panel's chrome moves out of the viewer bar into a 36-point header:
  name, Edit in MacEase, Open, stepper, close. Quick Look's title bar and its
  "Open with App" button are the precedent; the Japanese "“%@”で開く" is
  QuickLook.framework's `Localizable.loctable` string for "Open with %@" on
  macOS 27.2 (read 2026-12-07). The viewer bar no longer reserves trailing
  room for the panel's controls, so the `previewBarTrailingInset` environment
  value is gone.
- Edit appears only when the Finder menu's Edit Photo or Edit Video entry
  applies (`MenuLayout.isApplicable`) and opens it through the existing panel
  route; Open uses the default app from Launch Services and is hidden for
  folders, which are already open in Finder. Default app, kind and editor are
  read off the main actor per selected file; a file that vanished keeps its
  name with no actions and the reason is logged.
- Stepping to a file that loads slowly once named the new file and enabled
  its buttons while the old file's content still showed. The name now follows
  the selection at once, as the body's dimmed content and spinner already say
  "loading", and Edit and Open stay disabled until the selected file's
  content or failure message shows (`FinderPreviewState.actionURL`). Keeping
  the old name until the new file is ready was rejected: Apple's guidance is
  to answer input immediately, and the stepper's count has already moved, so
  an old name would disagree with it.
- The buttons are plain SwiftUI buttons in the existing non-activating panel
  (`becomesKeyOnlyIfNeeded`), so a click acts without making the panel key;
  only Close keeps its resting fill, as before.
- Overlap mode alone gets a collapse control, because only there the pane
  covers Finder. It shrinks the panel to a 28×72 point tab centred on its
  trailing edge, which expands it again. The state lives in
  `FinderPreviewState` for the session; following Finder re-applies it, and
  the storage bar sees the tab's frame. Hover-to-expand was not added: a
  click target is predictable and reachable with VoiceOver.

### Colour

- The palette's minimal well read as an empty button for white and a blob for
  black. It becomes the standard `NSColorWell` default style, which opens the
  system colour panel, with eight recent colours and an eyedropper beside it.
  Recents live in one session object shared by all editors, as the menu bar's
  Last Color lives until quit; nothing is saved. Colour-panel drags would fill
  the row with intermediate colours, so a well change counts only after 0.6 s
  without another, while a recent swatch or eyedropper pick counts at once.
- The eyedropper and Pick Color from Screen share `ColorSampling.sample`
  (`NSColorSampler`). Cancelling the magnifier changes nothing.
- Visible confirmation for the menu bar pick reuses the app's existing
  transient feedback, the notification banner `BatchNotifier.notify` already
  posts, titled "Copied as HEX" (「HEXとしてコピーしました」) with the copied
  text as body. It follows the Notifications setting like every other banner;
  VoiceOver keeps its announcement. A floating HUD window was rejected as a
  new window style.
- While writing the Styles grid it became visible that the engine's Warm style
  and positive Warmth make pictures cooler: `CITemperatureAndTint` with a
  higher target neutral shifts toward blue (measured: grey 128 becomes
  121/128/141 at 8500 K and 141/126/103 at 4500 K). The filter treats the
  target as the light to correct for, so the engine had the sign backwards
  for both the Warmth slider (target 6500 + 2500 × warmth) and the styles
  (Warm 8500 K, Cool 4500 K). One function, `whiteBalanced`, now maps
  warmth to a target of 6500 − 2500 × warmth for the slider and the styles,
  with Warm and Cool at warmth ±0.8, the same 4500 K and 8500 K targets
  swapped. Photos, video playback, video export and the style tiles all
  render through `MediaAdjustments.applying(to:)`, so all of them change.
  A property test checks over random images that more Warmth never lowers
  the mean red-to-blue ratio and that Warm ends warmer and Cool cooler than
  Original.
- Edits saved before this change with Warmth or the Warm or Cool style now
  render with the opposite cast if reopened from the same values, and Warm
  is stronger than Cool because 4500 K is further from 6500 K in mireds.
  Edits are not stored between sessions and neither presets nor Copy Edits
  keep pixels, so no stored value needs migrating. Tint kept the filter's
  own convention (positive is greener); ADR 0108 reverses it.

### Save panels that never replace

- Report Save, Analyze Export and the archive browser's single-file export
  (the only `NSSavePanel` callers) never overwrite, yet AppKit asked "Replace?"
  for a taken name and the panel's note promised numbering. They now share
  `NewFileSavePanel`. Its delegate implements
  `panel(_:userEnteredFilename:confirmed:)`, which the AppKit header documents
  as running "before the user is potentially asked to replace a file"; on the
  confirmed name it appends the panel's extension as AppKit would, checks the
  folder with `lstat` (so a dangling link counts) and, for a taken name,
  presents `CocoaError(.fileWriteFileExists)` on the panel with the recovery
  "Choose another name." and returns nil. `panel(_:validate:)` was rejected:
  the header says it runs after the user has agreed to replace.
- The note says one thing in both languages: "Existing files are never
  replaced. Choose a name that isn’t taken." / 「既存のファイルは置き換えません。
  使われていない名前を選んでください。」 The error's first sentence is
  Foundation's (`FoundationErrors.loctable`, Err516.df on macOS 27.2: "The
  file “%2$@” couldn’t be saved in the folder “%1$@” because a file with the
  same name already exists." / 「同じ名前のファイルがすでに存在するため、ファイル“%2$@”を
  フォルダ“%1$@”に保存できませんでした。」).
- The engine's available-name rule stays for names taken between the panel
  and publication, with the existing "Saved as" message.

### Japanese terms

The audit found オーディオ and 音声 used for the same thing, マスク for redaction
and both 色 and カラー for colour controls. Each now follows the term macOS
itself uses most, counted on this Mac (macOS 27.2, 2026-12-07) over 3,864
`.loctable` files in `/System/Library/Frameworks`, `PrivateFrameworks`,
`/System/Applications` and `CoreServices` by exact English string:

| English | macOS Japanese (count) | MacEase |
|---|---|---|
| Audio | オーディオ (56), 音声 (2) | オーディオ |
| No Audio, Remove Audio, Audio Track | オーディオなし, オーディオを削除, オーディオトラック | オーディオ |
| Redact, Redaction | 墨消し (3, 1), as in Preview's Markup | 墨消し |
| Mask | マスク (2), a different concept | not used |
| Color | カラー (54) | カラー |
| Custom Color, Show Colors | カスタムカラー, カラーパネルを表示 | カスタムカラー |
| Background Color | 背景色 (3), 背景カラー (2) | 背景色 kept |

- 音声 stays only for speech (音声認識, the spoken-language setting and Clean
  Speech), where macOS also says 音声認識. A video's "sound" is its audio
  track, so "This video has no sound." becomes 「この動画にはオーディオがありません。」.
- 色 stays in compounds and counts (背景色, 色温度, 色合い, 寒色, 暖色, 減色, 色数,
  8色) and in prose about colour, where カラー would read as a control.
- The existing Japanese-terms test now scans every Japanese catalog value and
  README.ja.md for 音声 outside speech, マスク, and the colour-label variants
  that were replaced (指定した色, 画面から色, 最後の色, 最近使った色, バックの色,
  余白の色, 任意の色).

## Consequences

- The test host shows as a `UIElement` in `lsappinfo` for the whole run and
  the frontmost app does not change.
- Promoting the real app to a regular app is no longer exercised by app tests;
  the decision is.
- Markup item operations are tested through the model, the overlay's drag
  functions with explicit modifier flags, the menu table and the editor's
  responder. Choosing items from the real menu bar, a pasteboard round trip
  between two running editor windows and a real Option-drag with the pointer
  were not automated; two models sharing one private pasteboard stand in for
  the windows.
- The save panel's validation is tested through `takenNameError`. That AppKit
  keeps the panel open and never asks to replace when the delegate returns nil
  could not be automated (`NSSavePanel.ok(_:)` is not implemented and the
  panel cannot be driven in the test host) and needs a check by hand.
