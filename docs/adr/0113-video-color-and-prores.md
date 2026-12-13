# ADR 0113: Video color and ProRes fallback

Date: 2026-12-14

Status: Accepted

## Context

The reverse editor passes native YUV planes to VideoToolbox. Applying a
BT.709 tag to BT.601 samples changes the decoded colors. Separately, Apple’s
PQ conversion can place highlights within one code value of white before
lossy encoding. Some Apple silicon Macs lack a hardware ProRes encoder.

## Decision

For native SDR reversal, configure the encoder from the first output frame.
Keep BT.601 and the supported SD primaries. Retain the existing color path
for processed RGB and HDR. In Convert to SDR, reserve 2% of the output range
with a quadratic shoulder above 80% in each channel. Keep the original frame
immutable and reuse a buffer pool. For ProRes intermediates, let VideoToolbox
use its software encoder when hardware is unavailable.

## Consequences

The SDR pass adds a pixel copy within the existing frame budget. Software
ProRes can take longer. The existing frame, color, alpha, timing and output
verification requirements apply to both encoders.
