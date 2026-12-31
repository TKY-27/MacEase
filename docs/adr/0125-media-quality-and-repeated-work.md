# ADR 0125. Audio quality and repeated media work

Date: 2026-12-31

Status: Accepted

## Context

MP3 settings offered eight rates. The encoder planner recognized four.
For example, ordinary conversion rounded 160 kbps down to 128, and
explicit video extraction rejected 160. Some operations also repeated
work for every candidate or playlist item.

## Decision

- Keep FFmpeg and libmp3lame in the independent process from ADR 0053.
  Share the eight MP3 rates across Settings, import and the encoder.
  Validate an explicit extraction rate against the opened track. Keep
  the separate AAC policy for MP3 compression below 128 kbps.
- Mark the existing LAME seek header as Xing before computing its CRC.
  AudioToolbox then reads the declared frame count even for CBR. Keep
  the encoded audio frames, byte count, seek table and encoder delay.
- Favor quality for new conversions. Start with MP3 CBR 320, AAC and
  Vorbis 256, and Opus 192 kbps. MP3 VBR starts at quality 0. Preserve
  stored preferences. In the download window, Standard uses VBR 0 for
  MP3 and 256 kbps for AAC. Keep compatible tracks when possible.
- Ignore fixed bitrate choices for lossless extraction. Use 24 bits for
  decoded samples of unspecified depth. Retain the existing limits on
  known integer and floating-point precision. Raw AAC can reuse ordinary
  AAC-LC frames with the explicit no-SBR extension. Encode the audible
  range for native trims ADTS cannot represent.
- Apply surround weights to quad, 5.0, 5.1, 6.1 and 7.1 PCM. Exclude
  LFE from loudness in all three layouts that carry it. Measure peak
  across every channel and finish interpolation at the last sample.
  This affects explicit normalization only.
- When both tracks start at zero and audio duration is known, stage the
  selected soundtrack alone for fallback extraction. Reuse the MOV PCM
  profile, audio verification, resource limits and stream warnings.
  Other timings still use the full movie as a reference.
- Refresh a shared playlist once per batch and retain selected entries
  only. Verify the page and ID during every transfer. Share a counted
  probe only for the same unchanged staged file. When a single audio
  stream matches both the requested codec and container, skip the remux.
  Keep complete decode, omission consent, repair checks, cancellation
  and publication checks.
- Keep the native compression search order. An oversized remux can rule
  out changing only audio when its video payload alone reaches the byte
  limit. Reuse raster pixels at one scale for WebP, AVIF and JPEG XL
  stills. Stop at adjacent AVIF integer quality values.

## Consequences

Lossy conversions can still discard information. Higher bitrates and
24-bit exports consume more space. A shared list reordered during a
batch may require a new lookup on retry. No new dependency or license
exception is required. See the [measurements and implementation audit](../spikes.md#audio-quality-and-media-work-2026-12-31).
