# ADR 0097: Self-contained download inputs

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
that guards sockets (ADR 0096) rewrites yt-dlp's FFmpeg and FFprobe command
lines to insert those options before every input. yt-dlp uses its native
downloaders (`--downloader native`), so FFmpeg never fetches from the network.
The launcher also reports yt-dlp's FFmpeg downloader as unavailable, so
AES-128 HLS stays on the native downloader, which decrypts with yt-dlp's
built-in AES (the bundled build has no pycryptodomex); otherwise yt-dlp hands
such streams to FFmpeg. Formats whose protocol yt-dlp 2026.11.23 cannot fetch
without FFmpeg or an external program (RTMP, WebSocket and live-only
protocols) are not offered: analysis and the format selector share one list
(`MediaDownloader.fetchableProtocols`), checked by a test against the pinned
downloader table. HLS formats parsed from a manifest the native downloader
would hand to FFmpeg (an encryption method other than AES-128, such as
SAMPLE-AES) get the unfetchable protocol `m3u8_ffmpeg`, and yt-dlp's FFmpeg
downloader refuses any transfer it is still handed. QuickTime external references stay off through the pinned
demuxer defaults.

## Consequences

Concat, HLS, image-sequence and other referencing inputs fail before any
secondary read. Ordinary MP4, WebM, Matroska, MPEG-TS, audio and subtitle
outputs, merges and fixups keep working. Plain and AES-128 HLS, DASH, ISM and
HDS download natively; native AES is slower than a compiled library. A source
offered only over an excluded protocol is refused at analysis with a specific
reason. A stream yt-dlp still hands to FFmpeg mid-transfer (for example a
SAMPLE-AES variant behind a master playlist) fails with that same reason, and
FFmpeg is never started to fetch it.
