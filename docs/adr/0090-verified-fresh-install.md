# ADR 0090: Verify the release publisher before installation

Date: 2026-12-03
Status: Accepted

## Context

The 4.0.0 disk image and its app are self-signed. The install guide suggested
recursively removing quarantine as an alternative to approving the app. Welcome
also links to Full Disk Access, which a user can mistake for a setup requirement.

## Decision

Keep the normal Finder install and Apple's app-specific first-launch decision.
Offer an installation script for users with a trusted repository checkout and
a browser-downloaded DMG. Verify the published SHA-256 and the pinned SHA-256
of the disk image's leaf signing certificate before mounting a private copy.
Verify the staged app's deep signature, matching signer, release identifier and
quarantine before placing it in Applications. Verify any existing bundle by
the same signer and identifier before replacing it with the fully staged app.
Certificate rotation requires a reviewed pin change.

Document the two Finder entry points. Enabling the extension adds the direct
menu. The existing Services entry offers applicable operations on selected
files. Full Disk Access is optional for both during installation.

## Consequences

Installation requires write access to `/Applications` and stops if it is
unavailable. The script opens the installed app, except when the caller supplies
an explicit destination for staging. A certificate pin authenticates the
release publisher. It says nothing about the provenance of the installer itself
or Apple's malware checks. A mutable remote installer can change its own
verification logic before checking the disk image.
Removing quarantine after launch would discard provenance without evidence
that bundled helpers require separate user exceptions. A background updater or
automatic extension enablement would change separate user decisions.
