# ADR 0108: Tint direction

Date: 2026-12-07
Status: Accepted

## Context

ADR 0106 corrected the Warmth sign but kept Tint on the convention of
`CITemperatureAndTint`, whose target tint is the cast to correct for: a
target of +100 turns grey 128 into 100/138/105 (green) and −100 into
152/114/148 (magenta). The editor therefore made pictures greener as Tint
rose. Apple's Photos User Guide for Mac describes Temperature/Tint as
"color temperatures (blue to yellow) and tint (green to magenta)"
(<https://support.apple.com/guide/photos/adjust-white-balance-pht9b1d4a744/mac>),
and Lightroom Classic adds magenta at positive Tint
(<https://helpx.adobe.com/lightroom-classic/help/image-tone-color.html>). The
editor's Warmth already runs from blue to yellow.

## Decision

Positive Tint renders more magenta and negative Tint greener. The shared
`whiteBalanced` mapping negates the target tint, as it already negates the
temperature offset, so photos, video playback, video export and style tiles
agree. A property test over random images checks that more Tint never lowers
the mean of red and blue against green at any Warmth, that Tint never
reverses Warmth, and that zero Warmth and Tint leave pixels unchanged.

## Consequences

Edits made before this change with a non-zero Tint render with the opposite
cast if reopened from the same values. No built-in style uses Tint, and
edits, presets and Copy Edits store no pixels, so nothing needs migrating.
