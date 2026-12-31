# ADR 0126. Finder selection, compression and download scheduling

Date: 2026-12-31

Status: Accepted

## Context

Reading file sizes delayed the first preview. Sampling a short clip could
index a whole movie. Each download held a transfer slot during conversion
and verification. Target-size audio could require dozens of encodes.

## Decision

- Return Finder URLs first. Read sizes independently without prompting.
  Discard results for an old request, window or selection. Require complete
  selections and consistent input through release for optional gestures.
  Keep the activation deadline on the first Finder focus change.
- Capture repeatable commands at launch. Validate portable labels and
  image formats in the editor and on import. Image workflows always write
  a new file through the normal staging and commit path.
- Keep failed URLs in their window for selective retry. Load thumbnails
  for visible rows in batches of up to four through one guarded helper.
  Limit the decoded cache to 64 images. Keep two slots each for analysis,
  transfer and final processing. Acquire the processing slot before
  releasing the transfer slot to bound the number of waiting files.
  Use fixed signpost names without URLs or request data.
- For simple byte limits, skip already fitting audio and video after the
  external-reference check. Reuse the open movie and decode preview frames
  in order. Retain the full timeline index for random access in the editor.
- Budget for compatible audio without forcing a lower resolution step.
  Use measured payload size where available. For audio target sizes,
  correct the first miss using its actual size and bisect the remaining
  supported rates.
- VideoToolbox can miss the 92–100% band after proportional correction.
  If a smaller file fits and the two results show a positive slope, use
  that slope to aim at 96% once more, extrapolating at most one step.
  Keep the closest verified size under the cap. Two overshoots still
  follow the existing resolution and frame rate settings.
- Check packet timing and padding before raw AAC copy. When the user
  requested AAC and the timing cannot be represented, encode the audible
  timeline. Extract Original Audio still requires a compatible copy.
  Estimate audio-only staging from the selected track.
- Use the valid AVI stream clock for duration. Adjust the frame cadence
  only when a complete index shows uniform padding. Retain the existing
  demuxers and SVG tracer after the [local comparisons](../spikes.md#compression-and-format-checks-2026-12-31).

## Consequences

The selection count can appear before its size. Download conversion may
overlap network traffic, increasing peak load. Encoded size can vary
non-monotonically with bitrate. The search enforces the byte ceiling and
keeps the highest fitting rate it tested. No dependency changes.
