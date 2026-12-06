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
padding. Use the image settings' JPEG quality for opaque photographic inputs.

Read oriented dimensions and color information before allocating one bounded
canvas. Draw one ImageIO thumbnail at a time into sRGB or Display P3. HDR
inputs require an explicit SDR conversion before joining.

## Consequences

Undo removes one derived file. The sources and existing siblings are preserved.
Finder omits recognized animation extensions, including still WebP and GIF.
A sequence stored with an ordinary image extension can appear in the menu.
The host rejects it before publishing an output.
