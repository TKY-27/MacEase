# ADR 0094: Remove standalone actions

Date: 2026-12-07
Status: Accepted

## Context

The owner chose to reduce the Finder toolkit and its maintenance cost.

## Decision

Remove the standalone PNG tracing action and comparison window. Keep SVG
conversion with its existing path tracer, color count and embedded PNG option.

## Consequences

Saved menu placements for retired actions are ignored. Historical exports
retain their commit records and can still be undone.
