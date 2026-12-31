# ADR 0122. Combined file size in the Finder storage bar

Date: 2026-12-31
Status: Accepted

## Context

Knowing whether a selection fits on a volume requires both the available
space and the size of the selected files. ADR 0076 avoided direct file
access because selecting a file could prompt for access to its folder.

## Decision

Keep the existing default-on bar and honor saved preferences. Request the
logical size of each selected file from Finder while the bar can appear.
Use the same selection snapshot as the URL list. Refresh sizes when that
list changes and about every five seconds while it stays the same.
The bar never opens files, walks folders, requests consent or changes
Finder preferences.

## Consequences

Finder Automation is required for selection details. The bar shows a
count without a total for folders, packages and incomplete size reports.
An in-place edit can take a few seconds to appear. A narrow bar prioritizes
the combined size and capacity gauge.
