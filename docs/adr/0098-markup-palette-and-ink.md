# ADR 0098: Markup palette and ink

Date: 2026-12-07
Status: Accepted

## Context

Markup tools lived in the 300-point inspector, away from the image, with six
fixed colours, three sizes, boxes, arrows and text edited in a side field.
Owners asked for markup that works like Apple's Markup on iPhone: a palette of
pens, shapes, a ruler and a colour well at the bottom of the image. PaperKit
offers Apple's markup canvas on macOS 26, but it keeps items in view space with
its own undo, cannot list items before macOS 27, has no ruler on macOS and
would leave video markup on a second system. ADR 0070 requires markup in
source-canvas coordinates rendered by the engine for preview and export alike.

## Decision

Keep the engine's markup model and its single rendering path. Colours become
any sRGB value, sizes gain two steps, boxes and arrows become rectangle,
ellipse, line and arrow, and freehand strokes join as a new mark. PencilKit
only rasterizes ink, inside the engine, in the Aqua appearance and at a fixed
virtual scale (docs/spikes.md). A floating glass palette replaces the
inspector's tools; photo Markup hides the inspector. The palette uses the
system colour well, so the colour panel supplies grid, spectrum, sliders and
its eyedropper. The menu bar adds a screen colour picker built on
`NSColorSampler`, which needs no Screen Recording permission.

Annotations blend over the image in encoded sRGB, like the vector path shown
while drawing, so ink keeps its strength on release. Translucent strokes draw
opaque ink at layer alpha because PencilKit's pencil ignores ink alpha. Each
stroke seeds PencilKit's grain from its identifier. The engine's 100,000-point
limit is the only stroke budget: the editor thins strokes at capture and stops
a stroke where the budget runs out, keeping what was drawn.

## Consequences

Preview, export, video frames and Save Frame keep matching because they share
one renderer. Blending in encoded sRGB is an intended change for marks made
before this ADR: the translucent, anti-aliased edges of rectangles, arrows and
text in photos and videos render darker than before (a 50% black edge over
white moves from 188 to 127). Fully opaque pixels are unchanged, and mosaic,
blur and solid redactions are unaffected. Ink looks like Apple's pen, marker and pencil without adopting
PaperKit. Markup has no lasso, fill, signature, stickers or shape recognition.
Section 5's ban on custom glass now excludes this palette. Revisit PaperKit
when the minimum system is macOS 27 and video markup can use it too.
