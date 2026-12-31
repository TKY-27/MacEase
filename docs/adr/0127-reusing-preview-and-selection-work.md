# ADR 0127. Reusing preview and selection work

Date: 2027-01-01

Status: Accepted

## Context

Confirming a still image repeated the quality search. A movie too large
to remux could fill temporary storage before encoding began. A slow row
could delay an entire group of thumbnails. Finder size requests repeated
the URL lookup for every selected file.

## Decision

- Keep a still image's chosen quality, scale, size, settings and file stamp
  in the open panel for later previews and the submitted batch. Verify the
  input and freshly encoded bytes before accepting a match. Discard preview
  files as before. No hint enters preferences or repeat history.
- For an unedited, single-format AVC or HEVC track, count indexed samples
  within the presentation interval up to the byte limit. A track total can
  include hidden samples. An uncertain lower bound retains the remux attempt.
  Retry incompatible audio copies with encoding during compression.
  Use the fallback probe to reject unsupported audio exports before
  staging. Check the opened track again before encoding.
  For audio-only size searches, release a partially written refinement and
  keep the last fitting candidate on a write-space error.
- A timed FLV preview can start after the required stream headers. Measure
  missing duration once. Normal operations still check every tag for
  omitted streams and unexpected metadata. Reuse that inspection across
  independent readers only while the open file's identity, size and times
  match. Apply the same rule to Ogg page scans during audio size searches.
  For small clips under normal memory pressure, decode comparison
  frames concurrently. Budget copied audio by its measured bitrate so the
  preview boundary never needs to split a compressed packet.
- Retry a shared playlist lookup once on a transient network failure.
  Treat an empty analysis as a retryable row before removing duplicates.
  Return thumbnail results with their input positions as each finishes,
  under the same address, size and time limits. Refill freed slots up to
  four visible requests and cancel groups with no visible work remaining.
- Observe Finder selection changes where available and keep periodic
  checks. Coalesce requests and reduce polling for large selections.
  Match the ordered Finder references, window and folder before applying
  independently measured sizes. A direct click on an existing Finder window
  takes precedence over activation ordering, even after a focus notification.
  Recheck the physical button before replaying a pending drag.
- Use the current menu values in both searches. Apply the same preset
  validation when editing, exporting and importing. Recheck compression
  permissions before offering a saved action on a new selection.

## Consequences

If Finder omits a notification, a large selection can take about a second
to refresh. Bulk reads fall back to individual requests. A slow thumbnail
can keep a shared helper alive until the last visible request finishes.
Preview estimates still depend on the sample. Saving always performs the
usual validation and commit steps.
