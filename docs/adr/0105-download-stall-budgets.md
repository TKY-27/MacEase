# ADR 0105: Inactivity limits for download helpers

Date: 2026-12-07
Status: Accepted

## Context

Socket timeouts cover individual requests. A suspended extractor, transfer or
decoder can still retain a download slot indefinitely.

## Decision

Measure inactivity only while the Mac is awake. Analysis allows 60 seconds without output on either pipe; gallery route lookup and the streaming repair packet listing allow 30. Local packet counting reads the entire file before emitting JSON and has no inactivity deadline. Transfers allow 60 seconds without a tool line on either pipe or a change in the set, size or modification time of regular files anywhere in the item’s staging directory. A reported yt-dlp download sleep extends that deadline by the announced duration. Conversion, repair and full decode allow 60 seconds without either advancing FFmpeg output time or the same staged-file activity. A timeout fails only the stalled item. Cancellation remains available throughout.

The launcher ignores user configuration. It requests neither retry sleeps nor request pacing nor premiere waits. Live and upcoming transfers are filtered out. Native fragment retries report a warning, including after HTTP 429. The pinned downloader can also sleep until a format becomes available; its download message announces the interval. Transfer diagnostics stay enabled.

## Download decisions (ADR 0075)

For MP4 and WebM, stop an item when the probed file contains tracks that
would be omitted. Keep the private staging directory through the existing
staging registry. Activity groups the finished items by the exact set of
omissions and lists their titles. Closing Activity preserves pending groups.
Approval resubmits only that group with identity-bearing input stamps and
its own approved kinds. Declining releases the staged files without saving.
No download slot is occupied while Activity holds a decision.

## Consequences

A long job can finish while it makes progress. A silent healthy helper can
also reach the inactivity limit. The affected item reports the timeout and
releases its slot. User cancellation retains its separate reason.
