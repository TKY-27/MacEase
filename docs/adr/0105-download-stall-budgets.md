# ADR 0105: Inactivity limits for download helpers

Date: 2026-12-07
Status: Accepted

## Context

Socket timeouts cover individual requests. A suspended extractor, transfer or
decoder can still retain a download slot indefinitely.

## Decision

Use the existing subprocess watchdog. Give ordinary analysis, transfer,
conversion and full verification 60 seconds of inactivity, matching the local
transcode allowance and allowing two socket-timeout intervals. Short route
lookups and packet probes use the local 30-second probe allowance. Analysis
counts output on either pipe, transfers count growth of regular staged files,
and FFmpeg counts advancing output time. Apply the same limits to repair.

## Consequences

A long job can finish while it makes progress. A silent healthy helper can
also reach the inactivity limit. The affected item reports the timeout and
releases its slot. User cancellation retains its separate reason.
