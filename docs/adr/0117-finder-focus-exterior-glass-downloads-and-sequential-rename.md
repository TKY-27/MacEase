# ADR 0117. Finder focus, exterior preview, downloads and sequential rename

Date: 2026-12-26
Status: Accepted

## Context

Opening a Finder command could interrupt work in another app. Long jobs
also opened Activity even when no decision was needed. Finder's own preview
area varies by view and competes with the user's built-in preview. Media
selection could pair a video with the wrong soundtrack. A series of renames
can reuse names that earlier moves must first release.

## Decision

- Open run requests and Finder commands with activation disabled. Explicit
  Open and Update actions can activate MacEase. An interactive host checks
  the window under a right-click or Control-click before handing focus to
  Finder. Require Finder's current PID and a normal window layer. Use a
  `.listenOnly` event tap so Finder receives clicks without waiting for the
  host. Capture the event's window number and target PID at receipt. Never
  look up a window by coordinates after dispatch because the original window
  may already have closed. On Finder activation, reveal visible MacEase
  companion windows on the active Space without making them key. Restore
  temporary Space flags after migration. Keep the Finder window clicked
  from MacEase above companions and suppress ordering for context clicks.
  Observe existing Finder focus notifications without writing AX attributes.
- Keep Diagnostics & Logs local. Limit the log view to recent, redacted
  entries from this process. Failure surfaces pass only typed categories
  and operation IDs to Report Issue. Render a closed set of fields for
  clipboard and browser review, with environment details off by default.
  Opening the GitHub form is an explicit handoff to the browser. No app
  networking, automatic submission, raw errors, file details or log export.
- Show running jobs on request. Automatically show the nonactivating Activity
  panel only for failures and unanswered questions. Remove successes, skips
  and cancellations immediately, including successes with notes. Closing the
  panel preserves pending decisions, running work and durable Undo. Track
  the original batch and item indices through retries and prompts. Clear
  completed failures even when the same row has pending questions. Resolve
  retries and matching saves from the same editor before counting the 20
  retained results. A download row follows retries from either window and
  uses the original selection's receipt when continuing staged work. This
  replaces the timer in ADR 0052 and refines dismissal in ADR 0058.
- Reserve one UUID per HatchZip extraction when planning the batch and keep
  the existing UUID on Resume. The helper writes a manifest during extraction,
  so Activity must exclude all active UUIDs when another job refreshes it.
- Attach a Liquid Glass pane outside Finder, preferring the right when both
  sides fit equally. Offer a collapsible tab on either side and require an
  explicit expansion before covering files. Respect Reduce Transparency and
  Increase Contrast. This refines ADR 0106 and replaces the interior placement
  in ADR 0112. Keep ADR 0095's prohibition on moving or resizing Finder.
- Analyze links without running the simulated save. Reuse compiled
  selectors only within a single analysis. For subtitle downloads with
  their own page, verify the selection during fresh extraction at transfer
  time. Also match the resolved page before fetching bytes because different
  pages can have the same extractor ID. Verify both fields on the receipt.
  This revises the extra subtitle probe in ADR 0092. Keep the
  position lookup for shared lists and never cache media URLs or cookies.
- Use the same yt-dlp selection and reachability checks during analysis and
  transfer. Rank playable video and audio separately, prefer healthy formats
  over `DAMAGED` ones and favor the original soundtrack. Choose audio before
  applying a video height cap so a lower resolution cannot switch the
  language. Reuse equivalent embedded audio when the language is known.
  Allow silent video. Put the chosen audio first when merging. Mark only
  the first audio track as default in Original Format and MKV remuxes so
  playback agrees with Audio Only. For a single Original Format video with
  multiple audio tracks, correct conflicting or missing defaults on the
  staged file. Remux supported Matroska streams. For MP4, M4V and MOV, edit
  only the audio `tkhd` enabled bits. Remuxing can discard artwork and
  chapters, and exporting all tags can exceed the probe output limit.
  Run both input packet scans concurrently and require both to pass.
  Inspect both staged inputs for omitted streams before merging. For MP4,
  copy compatible tracks and normalize HEVC for `hvc1` with `hevc_mp4toannexb`
  when needed. Retain `hev1` for streams requiring in-band parameter sets.
  When converting, preserve variable frame timing with `-enc_time_base:v demux`
  and encode high-bit-depth or HDR video as HEVC Main10. Read the codec and
  dimensions summary from the verified output. Keep ADR 0112's independent
  queues. Accept multiple links and capture each edited base name with its
  selection before download. For WebM and Matroska Opus, use the decoded
  final frame length and pre-skip when copying packets into Ogg. Millisecond
  timestamps alone cannot preserve sample-accurate trimming.
- Preserve the original Finder selection when opening Rename. A right-click
  on the folder background targets the open folder. Preview a filtered,
  sorted inventory and freeze the approved changes. Group dependent
  names by directory and reject ancestor and descendant targets together.
  Number directory collisions after the entire name (`trip.2026 (2)`).
  FileCommitter requires persistent object IDs and exclusive rename support
  (as on APFS) for all sequences. Move chains from the free end and break
  cycles through a unique sibling. Record intent before moving and reverse
  incomplete work on failure or relaunch. Retry unreadable or unresolved
  intents before the next commit. Read-only operations never trigger or
  require recovery. Keep history compaction and normal Quit independent
  of that retry. Clearing history takes the commit gate only
  for pending recovery, since an Undo file presenter can request a clear
  while the writer holds that gate. Undo skips changed or occupied groups as a
  unit. A failed move leaves the rolled-back batch available for another
  attempt. Older records need grouped Undo only for dependencies between
  different entries, so ordinary case-only changes still work on exFAT.
- Open Rename Downloaded Files from saved media rows in list order, with
  numeric numbering selected. Match saved identities, show how many subtitle
  files will change and preserve the chosen language and format even when
  the video was renamed independently. Persist companion groups
  so Undo can skip a pair together even after relaunch. Broadcast committed
  paths and successful restores to open download windows. Match each row
  against its own saved file identities, including when a path is reused
  or its parent folder is renamed before the batch finishes. Exclude
  ambiguous paths when several hard links match the saved identity.
- Reuse prefetched directory metadata and sorted indices for repeat previews.
  Read EBML marker bytes from the current window without a one-byte array.
  Reuse verified media probes only for matching paths, stamps and identities.
  Strip Go debug symbols and enable full HatchZip LTO. Request lossless
  compression after signing, then verify the staged app. No codecs or models
  are removed.
- If history cannot be saved after Undo has restored files, carry the
  actual outcomes back to the host. Refresh Recent, report the restored
  count and explain the history error separately. Preserve the first
  failure or skip in the same message. Fall back to an in-app message if
  notifications are disabled, denied or undeliverable. Only failed entries
  remain eligible for another attempt.

## Consequences

The host leaves Finder's native preview and window geometry alone. Users can
inspect progress from the menu bar and find successful work in Recent.
Downloads retain source attribution independently of edited names. Sequential
rename cannot overwrite an unrelated destination. If recovery cannot prove
file identity, further commits stop until recovery succeeds.
