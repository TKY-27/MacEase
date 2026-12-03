# ADR 0091: Turn on the Finder extension in place

Date: 2026-12-03
Status: Accepted

## Context

The owner had to visit System Settings twice on first run to get a working
Finder menu: once for the Finder extension through Turn On…, and once more
because Welcome also offered Full Disk Access. Only the Finder extension is
needed for the right-click menu. Folder access, Full Disk Access, notifications
and Open at login are optional, and Finder Preview already asks for its own
permissions when it is turned on.

Measured on macOS 27.2: `/usr/bin/pluginkit -e use -i <extension ID>` enables a
Finder Sync extension at once without System Settings, and `pluginkit -m`
shows the new state immediately. pluginkit also exits 0 for an ID it does not
know. When several copies of the app register the same extension ID, pluginkit
may enable another copy, and `FIFinderSyncController.isExtensionEnabled` in
this copy then stays false.

## Decision

Turn On in Welcome and Turn On Finder Extension in the menu bar run pluginkit
from the unsandboxed host, then read `isExtensionEnabled`. Only that read marks
the extension On. If pluginkit cannot run, exits non-zero, or the read stays
false, Welcome says why in one sentence and both open the extension's System
Settings pane as before.

Welcome keeps only rows that finish in the window: the extension,
Notifications and the Open at login switch, which stays on by default so Finder
menu actions start without delay. Folder access and Full Disk Access stay on
Settings > Folder Access, where they already were.

## Consequences

A new user turns on the Finder menu with one click and never sees System
Settings unless pluginkit fails. pluginkit is an Apple command-line tool, not a
documented API, so a future macOS may change it; the read-back keeps that
failure visible and the System Settings fallback keeps it recoverable.
