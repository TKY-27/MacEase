# ADR 0115: Signal encoder delay in native AAC output

Date: 2026-12-14

Status: Accepted

## Context

When the audio stage encoded AAC packets itself, the final writer lacked
the original encoder timing. Some players included the silent lead-in.
The [macOS 26 test](https://github.com/TKY-27/MacEase/actions/runs/49165333919)
found the same 44 ms delay at two markers with three track offsets.
On macOS 27, AVFoundation compensated for it while FFmpeg reproduced it.

## Decision

Send interleaved Float PCM to the final AVAssetWriter whenever a video
operation encodes AAC into MP4, MOV or M4V. This extends the path used for
timeline edits and speed changes. Let the writer express the priming and
padding from its own encoder. Keep the existing sample rate selection,
channel layouts and supported bitrate lookup.

## Consequences

The packet copy path stays independent. Other containers still need
encoded packets. Check both the original offset markers in AVFoundation
and the decoded onset and length in FFmpeg.
