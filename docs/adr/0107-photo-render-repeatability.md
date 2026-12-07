# ADR 0107: Photo render repeatability

Date: 2026-12-07
Status: Accepted

## Context

ADR 0101 limited its far-pixel byte-identity claim to serial exports. On the
same Mac, serial saves of identical 16-bit PNGs and float TIFFs differed with
a fresh Metal shader cache. Reusing that cache removed the differences. The
masked source was identical before the final Core Image render. Measurements,
including software rendering and the cost of changing backends, are in
[the shader-cache spike](../spikes.md#photo-export-and-the-metal-shader-cache-2026-12-07).

## Decision

Keep the current photo renderer and precision. Preserve the exact replacement
of covered decoded samples before analysis, geometry, adjustments and encoding.
Make no promise that two independently rendered exports have identical bytes.
Switching to accelerated OpenGL changed colours and took 25% longer for the
12 MP adjusted export. The current Core Image software-renderer option still
ran Metal on the tested Mac.

Compare masked source bytes exactly before warming any export shaders in the
privacy property. Run each distinct edit once before comparing independent
saves of the original and the altered input. Both the saved pixels and the
solid-mask frame comparisons remain exact with the shader state controlled.
The far-pixel property allows one native sample step only for 16-bit integer
or half-float RGB. Alpha, 8-bit RGB, grayscale, and the privacy comparisons
remain exact. That step is a regression limit for the measured edits.

## Consequences

A pixel mismatch alone cannot distinguish shader-cache effects from an
incorrect mask. A difference at the materialized mask boundary, or between
the two measured saves after preparation, fails the privacy property.
