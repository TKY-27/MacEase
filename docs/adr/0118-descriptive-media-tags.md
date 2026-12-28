# ADR 0118. Omit descriptive media tags

Date: 2026-12-27
Status: Accepted

## Context

A title, location or cover image could prevent replacing a file when
the target format could not represent it. Users had to change save mode
or remove the tags in a separate operation.

## Decision

Omit source descriptions from local image, video and audio transforms
in both save modes. This includes compression, edits, conversions, masked
exports and fallback decoding. Do not warn or refuse a replacement for
those fields. Discard the former list of inherited fields for masked
output. Keep the stricter rules for previews, custom profiles and file
attributes on masked saves. Ignore the old platform GPS preference.

Retain color, orientation, timing and track playback protections. Ask
before omitting content such as chapters, timed metadata, subtitles or
extra tracks. Validate input structure and staged output as before.

## Consequences

Keep the original for its embedded descriptions. Undo can restore a
replaced original while it remains in the Trash. Ordinary file dates and
Finder tags still follow section 3.5. The selective Remove Metadata action,
unchanged files and original downloads retain their existing behavior.
Encoders can generate technical fields. Conversion alone cannot guarantee
anonymity.
