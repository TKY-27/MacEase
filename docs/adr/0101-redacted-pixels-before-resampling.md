# ADR 0101: Redacted pixels before resampling

Date: 2026-12-07
Status: Accepted. ADR 0104 supersedes the export repeatability condition.

## Context

Core Image applies a later rotation, scale or crop lazily. It pushed those
transforms into the redaction blend, so the blend's background was resampled
separately from its mask. Pixels next to a redaction then mixed in hidden
pixels: two photos differing only inside a solid redaction gave different
edges after a 14° straighten.

Fixing that one path left four more, each shown by a probe: joined video clips
were scaled to the canvas before their redactions, auto-enhance analysed the
unredacted photo, a mosaic or blur created before an overlapping solid
redaction read the solid region's hidden pixels, and the video preview masked
at a different stage from export. Rendering the redacted photo "like the
source" also re-encoded every other pixel: a black mask over a black area of a
16-bit Display P3 photo changed 42,913 bytes elsewhere, because Core Image
resamples a re-rendered bitmap differently from the original.

## Decision

One stage turns decoded source pixels and their redactions into the masked
source, at the source's own resolution. It replaces solid regions with black
first; every mosaic and blur region then reads that fixed image, whatever the
creation order. Redactions drawn on a canvas map back to each source's pixels
through the right-angle transform that placed it there, rounding outward, with
the mosaic grid's anchor and block size mapped the same way. Its output is a
Core Image intermediate, so nothing later is fused into it.

Every path that produces a saved file, or statistics for one, reads only that
stage: photo export and Copy Edits, auto-enhance analysis, video export of
single and joined clips, frame stills, and the photo and video previews. A
photo export writes the stage's covered pixels into a byte copy of the source
in the source's own layout, so every other byte is unchanged and the rest of
the pipeline sees the same bitmap as without redactions. Layouts Core Image
cannot write (CMYK, indexed, packed) are first converted to RGB at their own
depth. While a redaction is dragged, the preview keeps the same stage on the
GPU instead of making the byte copy.

## Consequences

For saved files, no output pixel depends on a decoded source pixel under a
solid redaction, and decoded pixels under mosaic or blur reach the output only
through block means or blurred values. Without auto-enhance or a local
adjustment, pixels of an SDR photo saved as PNG or TIFF farther from a
redaction than resampling reaches are byte-identical with and without it for
8-bit, 16-bit and floating-point RGB and grayscale sources with a system
colour profile when the exports are rendered one at a time; a masked photo
whose profile the system did not make is converted to a system profile
(ADR 0103). Auto-enhance analyses the masked
photo, so adding a redaction can change its corrections and with them every
pixel; highlights, shadows, noise reduction and sharpness read masked pixels
within their radius; an HDR photo is tone-mapped by the masked pixels'
headroom (ADR 0103); and lossy encoders may change any pixel. Property tests
check both guarantees across generated edits, depths, joined clip sizes and
4:2:0 and 4:2:2 frames. What a saved file inherits besides its pixels is
decided by ADR 0103.

The guarantee stops at decoding. Chroma upsampling ties decoded pixels up to
one pixel past a 4:2:0 or 4:2:2 chroma sample to it, and in H.264 a change
under a redaction changed decoded pixels across a whole 64 × 64 frame, so a
redaction must cover its content with a margin. Reversed segments are exported
from MacEase's HEVC intermediate, so for them it holds for the intermediate's
decoded pixels. Growing redactions to the chroma grid was rejected: it helps
only uncompressed subsampled sources.

A photo export with redactions copies the decoded source once more. Dragging a
redaction over a 12-megapixel photo renders in 8 to 12 ms, as before.
