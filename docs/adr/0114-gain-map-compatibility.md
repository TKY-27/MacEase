# ADR 0114: RGB gain maps and masked SDR photos

Date: 2026-12-14

Status: Accepted

## Context

ImageIO on macOS 26 reports ISO and Adobe metadata for a single RGB
gain map in a JPEG. Refusing the planar Adobe entry prevented the whole
image from being read. Separately, removing a gain map during redaction
left some SDR copies in the source Adobe RGB space, which failed output
verification.

## Decision

Decode planar Adobe maps with the same bounded Core Image path as ISO
maps when the channel metadata carries the Adobe gain-map namespace.
Keep the two calibrations separate. Apply the existing geometry, sample
and metadata checks to each map.

For a masked SDR base with an auxiliary map, convert the masked pixels
into sRGB or Display P3. Never re-open the original to recover highlights
after masking. True HDR pixels still use the headroom of the masked image.

## Consequences

Unsupported maps and verification failures retain the refusal and
new-file policies from ADRs 0012 and 0019. Ordinary SDR photos keep the
system profile selection from ADR 0103.
