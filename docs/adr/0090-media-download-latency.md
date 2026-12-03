# ADR 0090: Media download latency

Date: 2026-12-03
Status: Accepted

## Context

Each standalone download extracted the same page twice after analysis. Both
calls paid Python import costs and could invoke the JavaScript solver. On the
current YouTube player the October yt-dlp release returned a partial format list.

## Decision

Pin the November 23 yt-dlp source release with its existing EJS 0.8.0 dependency.
Precompile the modules imported by yt-dlp startup, extractor discovery and
YouTube at build time. Use checked source hashes and bundle-relative filenames.
Keep the solver-only QuickJS CLI and isolated, read-only Python launches.

Resolve standalone media in the transfer command. Check the extraction's
canonical page and ID before committing, and use its title and duration.
Keep a separate probe when a shared playlist index or requested subtitle must
be refreshed, or an audio-only request also specifies a video resolution.
Allow four concurrent fragments per native HLS/DASH download.

## Consequences

Compiled modules add bundle bytes and avoid compiling the same source for each
command. Stream URLs and cookies never need to be cached between invocations.
Retry resolves from the page again. Fragment concurrency overlaps request
latency when the server supports it. See the measurements in `docs/spikes.md`.
