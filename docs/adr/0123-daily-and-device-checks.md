# ADR 0123. Daily checks and device acceptance

Date: 2026-12-31
Status: Accepted

## Context

The download watchdog tests exercise real deadlines. Repeating these waits
for every edit costs several minutes. The host already provides isolated
preferences for testing old settings. Separate build and host invocations
also signed the same helpers and generated the same project twice.

## Decision

Use `make test-quick` for daily work and `make test-download-timing` for the
two real-time checks. Keep both in the sequential `make test` suite, CI and
device acceptance. Run preference migration checks in the app suite with
the same assertions. Share project preparation between the build and host.

## Consequences

The quick run cannot establish timeout behavior. Device acceptance still
requires nonempty package and app results with zero skips. The focused
`make test-feedback` command now needs the app's build dependencies.
