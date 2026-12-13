# ADR 0112: Download queues and Finder preview placement

Date: 2026-12-14

Status: Accepted

## Downloads

A slow site used to hold up all results. Allow two simultaneous page analyses
across windows, independent of the two download slots. Present completed items
in input order. Starting a download captures the destination and choices for
that item. Editing the next request cannot change work in flight. Keep URLs in
memory and persist only the tab, per-kind formats, audio quality and caption
file format.

## Finder Preview

Only Finder can reserve space in its file view. When the user opens the native
preview, place the host panel over the identified preview scroll area, leaving
the divider accessible. A read-only Accessibility query identifies the area.
WindowServer supplies positions during a drag. Finder can change its hierarchy,
so never infer the file boundary from a fixed width. Use adjacent space or a
collapsed edge tab when the area cannot be identified. This keeps the no-write
rule in ADR 0095 and changes the initial overlap state in ADR 0106.
