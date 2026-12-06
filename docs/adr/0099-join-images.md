# ADR 0099: Join still images in Finder

Date: 2026-12-07
Status: Accepted

## Context

Screenshots and comparison photos often need to share one canvas. Finder
selection order is unreliable, and its menu must fit the section 4.1 time
budget without opening files.

## Decision

Group Vertical, Horizontal and Grid under one More entry. Use natural filename
order for layout and output naming. Match the smallest common dimension to
avoid enlargement. Use PNG for lossless sources, alpha and transparent grid
padding. Use the configured JPEG quality for opaque JPEG, HEIC, HEIF and AVIF
photos. Switch to PNG for edges above 65,500 pixels within the memory budget.

Read oriented dimensions and color information before allocating one bounded
canvas. Draw one ImageIO thumbnail at a time into sRGB or Display P3. The
joined result is SDR. Draw the SDR base of Apple and ISO gain-map photos and
omit their gain maps. Activity reports the existing HDR-to-SDR notice once
per join. Native HDR pixels and HDR metadata without a usable SDR base
require an SDR copy first.

## Consequences

Undo removes one derived file. The sources and existing siblings are preserved.
Finder omits recognized animation extensions, including still WebP and GIF.
A sequence stored with an ordinary image extension can appear in the menu.
The host names the offending file when refusing a sequence or HDR input.
