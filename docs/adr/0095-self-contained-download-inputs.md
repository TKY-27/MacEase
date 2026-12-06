# ADR 0095: Self-contained download inputs

Date: 2026-12-07
Status: Accepted

## Context

ADR 0077 and the local fallback (section 25.3) open media only as
self-contained files. Downloads did not: probing, conversion, subtitle
conversion, verification and repair opened staged files by path with automatic
demuxer detection, and yt-dlp's own FFmpeg merger, fixups and audio extraction
did the same. A staged file with a media name can hold a concat or playlist
script, so a download could make FFmpeg read other local files into the result.
yt-dlp exposes no option for the inputs of its FFprobe calls.

## Decision

Every FFmpeg and FFprobe open of downloaded media uses
`-protocol_whitelist file`, a `file:` input and the fallback's self-contained
demuxer list plus WebVTT and SRT (`MediaInputPolicy`). The same Python launcher
that guards sockets (ADR 0094) rewrites yt-dlp's FFmpeg and FFprobe command
lines to insert those options before every input. yt-dlp uses its native
downloaders (`--downloader native`), so FFmpeg never fetches from the network.
QuickTime external references stay off through the pinned demuxer defaults.

## Consequences

Concat, HLS, image-sequence and other referencing inputs fail before any
secondary read. Ordinary MP4, WebM, Matroska, MPEG-TS, audio and subtitle
outputs, merges and fixups keep working. A stream that yt-dlp could only fetch
through FFmpeg now fails instead of bypassing the socket guard.
