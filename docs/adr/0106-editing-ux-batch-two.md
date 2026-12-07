# ADR 0106: Editing UX, second batch

Date: 2026-12-07
Status: Accepted

## Context

ADR 0104 made an open editor promote MacEase to a regular app. The app-hosted
test runner ("MacEase Tests") runs the same code, so every test that opened an
editor gave the test host a Dock icon and a menu bar and activated it, taking
focus from whatever the person using the Mac was doing; several test runs at
once left several icons. The cycle 2 UX audit (2026-12-07) also ranked the
editing improvements this ADR records, after those ADR 0104 shipped.

## Decision

### The test host stays out of the way

- `HostConfiguration.interactive` comes from the `MacEaseInteractive`
  Info.plist key, `YES` in Debug and Release and `NO` in `DebugTests`. Only an
  interactive host switches the activation policy or activates itself.
- Windows are ordered in through `HostConfiguration.present`, which activates
  an interactive host and puts a test host's window behind the desktop picture
  (one level below the desktop window). Sheets inherit the level. Moving the
  windows off every display was tried and rejected: AppKit pulls a titled
  window back on screen when it is ordered in and again when a sheet opens.
- The editor host still computes the policy it wants (`wantedActivationPolicy`)
  from open and closing editors; the tests check that decision and that the
  test host's real policy stays accessory.
- Tests that order their own windows in put them behind the desktop too and
  no longer call `NSApp.activate()`. Finder Preview's stand-in Finder windows
  already sit off every display and keep their levels, because those tests
  check ordering against the pane's real level.

## Consequences

- The test host shows as a `UIElement` in `lsappinfo` for the whole run and
  the frontmost app does not change.
- Promoting the real app to a regular app is no longer exercised by app tests;
  the decision is.
