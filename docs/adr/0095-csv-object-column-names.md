# ADR 0095: CSV object column names

Date: 2026-12-07
Status: Accepted

## Context

CSV to JSON and XML use header cells as field names. Duplicate names are
ambiguous. An unnamed column has no field name supplied by the author.

## Decision

Reject empty and whitespace-only names in object conversions and identify the
first offending column by position. Preserve every character of other names.

## Consequences

The author can supply the intended name and retry with the original values.
Tabular displays and exports keep positional columns, including unnamed ones.
