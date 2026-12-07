# Contributing to MacEase

Thanks for your interest in MacEase. This guide explains how to propose changes
and what reviews look for.

## Ground rules

- Be respectful. See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
- **Never lose a user's file.** Any change that touches file handling must keep
  the commit model in [docs/SPEC.md](docs/SPEC.md) section 3.5 intact.
- **Source policy.** GPL, LGPL and AGPL sources may be read to study architecture
  and algorithms. Never copy, translate, adapt or incorporate their code into
  MacEase. Implement independently. Bundled dependencies must be permissively
  licensed, pinned and attributed. See [ADR 0013](docs/adr/0013-flect-style-menu-first-direction.md).
- AI-assisted contributions are welcome, but you must understand, test and stand
  behind every line you submit.

## Before you start

- **Bugs:** search existing issues, then open one with the bug template.
- **Features:** open a feature request first. MacEase keeps its Finder menu
  short, so new menu items need discussion before code.
- **Small fixes** (typos, translations, obvious regressions) can go straight to
  a pull request.

## Development setup

Requirements: a Mac with Apple Silicon, macOS 26 or later, Xcode 26 or later
(Xcode 27 for macOS 27 features), and Homebrew.

```sh
git clone https://github.com/TKY-27/MacEase.git
cd MacEase
make bootstrap   # tools, native dependencies, Xcode project
make build
make test
```

Debug builds are named "MacEase Dev" with their own bundle ID, so they can run
next to an installed release. Onboarding cannot continue while the app is
outside `/Applications` or `~/Applications`, so install it before first launch:

```sh
make install-dev
```

This builds, copies the app to `/Applications/MacEase Dev.app`, signs it with a
local identity kept in `~/Library/Application Support/MacEase Dev Signing` and
opens it. Xcode’s ad hoc signature changes with every build, which makes macOS
drop Accessibility and Automation grants; the local identity keeps them.
The new build is signed and verified beside the installed app before it
replaces it, so a failed install leaves the installed app running.

Then enable the "MacEase Dev" Finder extension in onboarding, or open System
Settings > General > Login Items & Extensions and enable it under Finder
Extensions.

## Commands

Run from the repository root.

| Purpose | Command |
| --- | --- |
| Install tools, build native dependencies, generate the Xcode project | `make bootstrap` |
| Build the age helper and local AI resources | `make toolkit` |
| Rebuild native dependencies only | `scripts/build-deps.sh` |
| Generate the Xcode project | `xcodegen generate` |
| Build the app (Debug) | `make build` |
| Unit tests (build scripts, bridge, package) | `make test` (checks dependency scripts and JS isolation, then runs Go bridge and sequential Swift package tests) |
| Build and dev install script regression tests only | `make test-build` (audio fixtures use `MACEASE_AI_BUILD_PYTHON`, default `python3.11`; `scripts/test-install-dev.sh` injects install failures in a disposable directory) |
| Encryption bridge tests only | `make test-age` (uses the installed Go toolchain and pinned module dependencies) |
| Activity defaults and release-link migration in an isolated app | `make test-feedback` |
| Download integration against a controlled HTTP fixture | `make test-media-integration FIXTURE_URL=… FIXTURES=…` (add `CAPACITY=--capacity` for the disk-space check) |
| Compare release SVG conversion and measure selective ZIP preview | `make bench-features BASELINE=… CANDIDATE=… FIXTURES=… RESULTS=…` |
| App-hosted editor regression tests | `make test-app` |
| Full tests on a real Mac, including capability-gated and app-hosted tests | `make test-device` |
| Lint | `make lint` (runs `swift format lint --strict --recursive App AppTests FinderSync Packages`, then checks comment length) |
| Format | `make format` (runs `swift format format --in-place --recursive App AppTests FinderSync Packages`) |
| Create the release signing identity (into `build/signing/`) | `scripts/create-signing-identity.sh [--set-secrets] [dir]` |
| Release DMG locally (identity from an unlocked keychain file) | `MACEASE_SIGNING_KEYCHAIN=<path> make dmg` |
| Ad-hoc signed DMG for local testing | `MACEASE_ALLOW_ADHOC=1 make dmg` |
| Benchmarks | `scripts/bench.sh` |
| Regenerate the app icon and template glyph assets | `swift scripts/make-app-icon.swift` |
| Regenerate the DMG window background | `swift scripts/make-dmg-window.swift background` |

For the feature benchmark, generate the inputs with
`scripts/bench.sh feature.fixtures "$FIXTURES"`. Supply the two release
Benchmarks executables and a fresh results directory.

The media integration fixture serves `source.mp4`, DASH `manifest.mpd`, HLS
`playlist.m3u8` and an `index.html` video with English VTT subtitles.
Its `slow.mp4` route throttles the transfer and `disconnected.mp4` drops it
until the harness creates `recovery.enabled` in the fixture directory.
Use a disposable fixture directory shared with the server.

Builds treat warnings as errors. Keep these commands working; if one changes,
update this table and README.md in the same commit.

## Code style

- Swift API Design Guidelines and the repository's `.swift-format`.
- `make lint` must pass with zero warnings; builds treat warnings as errors.
- Comments explain why, never what, and stay short.
- No force unwraps, no dead code, no debug prints.

The binding rules are in [AGENTS.md](AGENTS.md) and apply to human
contributors too.

## Tests

- `make test` and `make test-device` run the Go bridge suite before the Swift package tests.
- Add or update tests for every behavior change.
- Tests that need hardware encoders, Apple Intelligence or downloadable OS
  assets must probe the capability and skip only when it is missing.
- Never weaken or delete a test to make it pass.
- When the pinned gallery-dl changes, `galleryAllowTableMatchesThePinnedRegistry`
  fails until you review `GalleryDownloader.allowedRoutes` against the new
  registry, then update the test's `reviewedRoutes` digest.

## Pull requests

- One logical change per pull request.
- Conventional Commit messages in English (`feat(image): add AVIF quality setting`).
- Fill in the pull request template, including how you verified the change.
- Update `docs/SPEC.md` (with its Changelog and an ADR) if behavior or a decision
  changes, and `CHANGELOG.md` for user-visible changes.
- User-facing strings need English and Japanese entries in the String Catalogs.

## Releasing

1. Set `MARKETING_VERSION` in `project.yml` and prepare the matching changelog
   section. Keep unreleased work under `Unreleased` until ready to publish.
2. Run `make lint` and `make test-device`. Resolve failures before tagging.
3. Package with `MACEASE_SIGNING_KEYCHAIN=<unlocked-keychain> make dmg`, using
   the existing **MacEase Release** identity. Never recreate an existing identity
   for a routine release. Inspect the DMG, signatures, Finder entitlements,
   bundled resources and notices, and verify its `.sha256` file. The installer check
   `scripts/test-install-release.sh <version> <signed-dmg> <sha256>` uses a disposable
   directory.
4. Complete the [manual release checklist](docs/spikes.md#manual-release-checklist)
   on the supported macOS versions and audit the repository before public
   disclosure. Push the reviewed commit to `main` and review available CI results.
   If hosted CI is unavailable or waived by the maintainer, record successful
   local build, test, lint, and packaging checks for the release sources.
5. Create and push `v<version>`. The release workflow requires the
   `MACEASE_CERT_P12_BASE64` and `MACEASE_CERT_PASSWORD` repository
   secrets. It publishes the signed DMG, matching media-tools source archive,
   both checksums, the stamped `dist/install.sh`, its detached signature
   `dist/install.sh.sig`, and matching changelog notes.
   When Actions is disabled, keep it disabled and use `gh release create` with
   `--verify-tag`, the locally verified DMG and source archive, both checksums,
   `dist/install.sh`, `dist/install.sh.sig`, and matching notes.
   Verify the installer before publishing manually:

   ```sh
   scripts/stamp-installer.sh "$version" "$dmg_sha256" | cmp - dist/install.sh
   codesign --verify --strict --detached dist/install.sh.sig \
     -R='identifier "io.github.tky27.MacEase.install" and certificate leaf = H"9082dc4834d061b107dee9605c0c7fbabb5ca3c7"' dist/install.sh
   ```

   Use the tagged version and the verified DMG's SHA-256 for these variables.
   Build those assets from the tagged commit. Never run automatic and manual
   publication for the same tag.
6. Download the published assets, verify the checksum, and confirm the public
   `releases/latest` API returns the expected tag and release page.

Never publish an ad-hoc test DMG or retag a published version. If a required
check is unavailable, retain a local release candidate and report the blocker.

## License

By contributing, you agree that your contributions are licensed under the
[MIT License](LICENSE).
