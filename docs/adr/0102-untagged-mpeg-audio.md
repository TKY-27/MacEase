# ADR 0102: Untagged MPEG audio identification

Date: 2026-12-07
Status: Accepted

## Context

The MPEG sync bits also occur in UTF-16 byte order marks. Four bytes can
describe a plausible MPEG header even when they contain no audio frame.

## Decision

For untagged MPEG audio, check the next header at the frame length given
by the first. The version, layer and sample rate must agree. Bitrate,
padding and CRC protection can change between frames.

## Consequences

Tagless fragments with only one header cannot establish an MP3 match.
A valid ID3 header still identifies tagged audio within the preview prefix.
