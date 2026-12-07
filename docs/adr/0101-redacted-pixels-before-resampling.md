# ADR 0101: Redacted pixels before resampling

Date: 2026-12-07
Status: Accepted

## Context

Core Image applies a later rotation, scale or crop lazily. It pushed those
transforms into the redaction blend, so the blend's background was resampled
separately from its mask. Pixels next to a redaction then mixed in hidden
pixels: two photos differing only inside a solid redaction gave different
edges after a 14° straighten.

## Decision

Redaction output becomes a Core Image intermediate before anything resamples
it, in photo previews, photo exports, video exports and the video preview.
Photo rendering also draws the redacted source into a bitmap in the source's
format, so the result equals editing a copy with the redaction painted in.

## Consequences

No output pixel depends on a pixel under a solid redaction. Under mosaic or
blur, output depends on hidden pixels only through the block means or blurred
values. Moving a redaction over a 12-megapixel photo costs 3 to 5 ms more per
preview render; other edits reuse the cached redacted preview source.
