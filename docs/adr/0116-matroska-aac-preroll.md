# ADR 0116. Preserve Matroska AAC-LC preroll in native output

Date: 2026-12-14

Status: Accepted

## Context

AVAssetWriter cannot infer the source encoder's delay from raw AAC packets.
On macOS 26 it duplicated the first packet. On macOS 27 a subsequent
reader reported a 2,112-frame edit even though the AAC-LC source required
1,024 frames. Synthesized trim and output timestamps alone did not
preserve the source edit. See the [comparison](../spikes.md#matroska-aac-lc-preroll-2026-12-14).

## Decision

For a full native copy with exactly one contiguous 1,024-frame AAC-LC
priming packet, write the first two packets to a short, self-contained
M4A in the job's staging directory. Describe the first packet with an
edit list and an ISO 14496-12 roll recovery group of distance −1.
Use the public CoreMedia sound description bridge for the sample entry.
Read the first packet through the same AVAssetReader path as a native
copy (ADR 0023). Keep its propagating attachments opaque. Verify the
payload, leading trim and output timestamp before passing it to the
writer. Shift subsequent output timestamps by the source CodecDelay
and preserve the first block's offset. Remove the prefix before writing
the destination.

## Consequences

The staging cost is independent of track length. Each packet and the
sample entry are capped at 64 KiB. Neither the input nor the finished
movie is patched. The codec delay, packet interval and AAC configuration
must agree. Range copies, HE-AAC, gaps between the first two packets,
other priming lengths and oversized inputs retain the previous packet
copy path. The limitation recorded in ADR 0056 still applies to them.
