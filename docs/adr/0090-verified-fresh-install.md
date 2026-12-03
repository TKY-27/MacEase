# ADR 0090: Preserve quarantine on fresh installs

Date: 2026-12-03
Status: Accepted

## Context

The 4.0.0 disk image and its app are self-signed. The install guide suggested
recursively removing quarantine as an alternative to approving the app. Welcome
also links to Full Disk Access, which a user can mistake for a setup requirement.

## Decision

Keep the normal Finder install and Apple's app-specific first-launch decision.
Offer a fresh-install script for users with a trusted repository checkout and
a browser-downloaded DMG. Verify the published SHA-256 and the pinned SHA-256
of the disk image's leaf signing certificate before mounting a private copy.
Verify the staged app's deep signature, matching signer, release identifier and
quarantine before placing it in Applications. Certificate rotation requires a
reviewed pin change. Leave updates manual.

Document the two Finder entry points. Enabling the extension adds the direct
menu. The existing Services entry offers applicable operations on selected
files. Full Disk Access is optional for both during installation.

## Consequences

The optional installer needs neither a separate Finder interaction for the disk
image nor elevated privileges when installing in the user's Applications folder.
It preserves Gatekeeper's assessment of the copied app. Another self-signed
certificate or different bundle layout cannot confer Apple notarization.
Removing quarantine after launch would discard provenance without evidence
that bundled helpers require separate user exceptions. A background updater or
automatic extension enablement would change separate user decisions.
