# ADR 0093: TOML 1.1 input

Date: 2026-12-03
Status: Accepted

## Context

The toml++ 3.5 series fixes a stack overflow with deeply dotted keys and
assertions in the parser. The official 3.5.1 single header also moves the
parser from TOML 1.0 to TOML 1.1.

## Decision

Pin the official toml++ 3.5.1 header by SHA-256 and use its TOML 1.1 grammar.
Keep the owned C bridge, conversion limits, JSON value mapping and output
reparse from ADR 0016.

## Consequences

TOML input can include multiline inline tables, minute-precision times and
the new TOML 1.1 escapes. The bridge still rejects NUL in keys and values.
The conversion tests cover the new forms and existing TOML round trips.
