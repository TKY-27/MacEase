# ADR 0110: Verification boundaries

Date: 2026-12-12
Status: Accepted

## Context

Finder dispatches actions through Objective-C selectors. A successful app build
alone cannot prove that a synchronous off-main caller can invoke them.
Package and host tests can also report success after skipping unavailable
capabilities. Native library cache hits used to bypass notice generation.

## Decision

Type-check a nonisolated caller against the real extension in `make lint`.
Use Swift's import list to keep MenuCatalog independent of UI and engine
modules. Run both suites in CI and require nonempty reports without skips
on the physical acceptance Mac. Resolve package tests from the committed
pins and regenerate notices independently of native compilation.

## Consequences

The Finder check needs the macOS SDK but no built native libraries.
Capability probes still apply on hosted machines. A new module import or
license identifier requires review. License labels cannot establish source
provenance, and a compile check cannot establish Finder delivery. Both
remain review or device checks.
