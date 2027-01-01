# Contributing to MacEase

Use this guide to set up a development build, run the checks for your change, and prepare a pull request.

## Ground Rules

- **Be kind and constructive.** See [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).
- **Never lose a user's file.** Anything touching file output, replacement, or Undo must preserve the commit sequence in [docs/SPEC.md](docs/SPEC.md) section 3.5.
- **Check licenses before reusing code.** You may read GPL, LGPL, or AGPL projects (such as FFmpeg, LAME, gifski, pngquant, or Clop) to understand ideas, **never** to copy, translate, or adapt code into MacEase ([ADR 0013](docs/adr/0013-flect-style-menu-first-direction.md)). Document new native libraries in [SPEC §3.7](docs/SPEC.md#37-native-dependencies), pin them in `Vendor/deps.lock` and review their permissive licenses and generated notices. Retain Flect’s Apache-2.0 license and notices if reusing its code. Isolated helper binaries are limited to the exceptions in `SPEC.md` sections 22–25.
- **Own what you submit.** AI-assisted work is welcome as long as you understand, verify, and stand behind every line.

## Before Writing Code

- **Bugs**: Search existing issues first, then open one with the bug template.
- **New features**: Start with a feature request. If you propose a Finder command, describe where it should appear and which selections should show it.
- **Small fixes** (typos, localization tweaks, clear regressions): Feel free to open a pull request directly.

## Local Setup

You'll need an **Apple Silicon Mac** running **macOS 26+** with **Xcode 26+** (Xcode 27 for macOS 27 SDK features) and **[Homebrew](https://brew.sh)**.

`make bootstrap` installs missing build tools (`xcodegen`, `cmake`, `meson`, `ninja`, `pkg-config`, **Rust 1.93+**, **Go 1.26.5+**, and **Python 3.11**) and compiles the pinned native libraries and bundled runtimes:

```sh
git clone https://github.com/TKY-27/MacEase.git
cd MacEase
make bootstrap     # tools, pinned native dependencies, Xcode project
make build         # Debug build + Mach-O signature/entitlement check
make test          # build-script, JS isolation, Go bridge, and Swift package tests
```

### Running a Development Build

Debug builds use the name **MacEase Dev** and a separate bundle ID (`.dev`), so they coexist safely with an installed release. Because onboarding requires the app to live in `/Applications` or `~/Applications`, install it with:

```sh
make install-dev
```

`install-dev` stages and signs **MacEase Dev.app** using a stable local identity in `~/Library/Application Support/MacEase Dev Signing` before swapping it into `/Applications` and launching it. Using a stable local certificate keeps your macOS Accessibility and Automation permissions intact across rebuilds (unlike Xcode's changing ad-hoc signature), and staging beside the destination leaves your running copy untouched if a build fails.

Once launched, click **Turn On** in the Welcome window (or enable **MacEase Dev** under **System Settings > General > Login Items & Extensions > Finder**).

## Command Reference

Run commands from the repository root. Builds treat all warnings as errors.

### Daily Workflow

| Command | What it does |
| --- | --- |
| `make build` | Re-signs bundled helpers, regenerates `MacEase.xcodeproj`, builds Debug, and verifies Mach-O signatures/entitlements |
| `make install-dev` | Builds, signs with your persistent local dev identity, installs into `/Applications/MacEase Dev.app`, and opens it |
| `make lint` | Checks Swift style and comment length, then type-checks Finder actions from a nonisolated caller and verifies MenuCatalog imports |
| `make format` | Formats all Swift sources in place with `swift format` |
| `make project` | Ad-hoc signs bundled helpers under `Vendor/build/` and regenerates `MacEase.xcodeproj` from `project.yml` |
| `xcodegen generate` | Regenerates `MacEase.xcodeproj` directly from `project.yml` |

### Testing & Benchmarks

| Command | What it does |
| --- | --- |
| `make test-quick` | Runs the package checks for daily work, excluding the two real-time download watchdog tests |
| `make test-download-timing` | Runs only the two download tests that wait for real progress and timeouts |
| `make test` | Runs `test-build`, QuickJS isolation probe, Go `age` bridge tests and sequential Swift tests using the committed `Package.resolved` |
| `make test-app` | Runs app-hosted tests (`MacEaseAppTests`) under the non-activating `DebugTests` host, after checking the idle test host’s [Metal usage cache](docs/spikes.md#metal-archive-usage-in-the-app-test-host-2026-12-31) |
| `make test-device` | Builds and runs all package and host checks in device mode. Empty suites and skipped tests fail acceptance. Project generation and helper signing run once |
| `make test-build` | Regression tests for dependency/media/AI-audio build scripts and `install-dev.sh` (`MACEASE_AI_BUILD_PYTHON` defaults to `python3.11`) |
| `make test-age` | Runs Go unit tests in `Vendor/AgeBridge` |
| `make test-js-isolation` | Runs the QuickJS isolation probe against the bundled `qjs` runtime |
| `make test-feedback` | Runs only the app-hosted notification, legacy Activity and release URL migration checks included in `make test-app` |
| `make test-media-integration FIXTURE_URL=… FIXTURES=…` | Runs download integration against a controlled HTTP fixture (`CAPACITY=--capacity` adds the low-disk check) |
| `scripts/bench.sh` | Runs release-optimized `Benchmarks` (`Packages/MacEaseKit`) |
| `make bench-features BASELINE=… CANDIDATE=… FIXTURES=… RESULTS=…` | Compares SVG conversion and selective ZIP preview across two release `Benchmarks` binaries (prepare inputs with `scripts/bench.sh feature.fixtures "$FIXTURES"`) |

<details>
<summary>Notes on the media integration fixture</summary>

The HTTP fixture serves `source.mp4`, DASH `manifest.mpd`, HLS `playlist.m3u8`, and an `index.html` video with English VTT subtitles. Its `slow.mp4` route throttles throughput, and `disconnected.mp4` drops connections until the harness writes `recovery.enabled` into the shared disposable fixture directory.

</details>

### Dependencies & Assets

| Command | What it does |
| --- | --- |
| `make bootstrap` | Installs missing Homebrew tools, builds all native libraries and bundled runtimes, and generates the Xcode project |
| `make deps` | Rebuilds `media-tools`, `CNative.xcframework`, `macease-hatchzip` and `swiftoffice` |
| `scripts/build-swiftoffice.sh` | Builds and signs the pinned SwiftOffice CLI for offline PPTX conversion |
| `make media-tools` | Rebuilds only the isolated Python / `yt-dlp` / `gallery-dl` / QuickJS-NG / FFmpeg runtime |
| `make toolkit` | Builds `macease-age`, offline `ai-audio` runtime & models, and the Core ML `Swin2SR` upscaler |
| `scripts/build-upscaler.sh` | Rebuilds only the Core ML upscaler in its pinned build-only Python environment |
| `swift scripts/make-app-icon.swift` | Regenerates the app icon and menu template glyphs |
| `swift scripts/make-dmg-window.swift background` | Regenerates `scripts/dmg-background.tiff` |

### Packaging & Release Signing

| Command | What it does |
| --- | --- |
| `scripts/create-signing-identity.sh [--set-secrets] [dir]` | Creates the self-signed release identity in `build/signing/` (never run for routine releases) |
| `MACEASE_SIGNING_KEYCHAIN=<path> make dmg` | Archives Release and packages a signed DMG, stamped `install.sh` + `.sig`, and media-tools source archive into `dist/` |
| `MACEASE_ALLOW_ADHOC=1 make dmg` | Builds an ad-hoc signed DMG for local packaging tests only (never publish) |

## Code Style & Testing Guidelines

Use the [repository map](docs/SPEC.md#32-repository-layout) to find a target and its tests. Read the [decision index](docs/adr/README.md) for design rationale and [platform measurements](docs/spikes.md) before changing a macOS workaround.

- Finder calls extension actions off the main thread. Keep the principal class and actions nonisolated. Read the tag and selection and open the host URL. The host owns file access.
- Use descriptive names. Do not name a declaration `data`, `info`, `item`, `manager`, `helper`, `util`, `process`, `handle` or `temp`. Keep code and documentation in English except for the localized READMEs, catalog entries and preset names.
- Follow Swift API Design Guidelines and `.swift-format`. `make lint` must pass with zero warnings.
- Write comments **only** to explain *why* (intent, constraint, trade-off, or surprise), in **fewer than eight words** (`scripts/check-comments.py` enforces this). Never leave TODOs or commented-out code.
- Do not use force unwraps, unsafe casts, type erasure to silence diagnostics, swallowed errors, silent fallbacks and debug prints. Reuse existing code before extracting helpers. Introduce a protocol, factory or layer only when there is a second implementation, product or caller.
- Add or update tests for every behavior change, and never weaken or delete a test to make it pass. Capability-dependent tests (hardware encoders, Apple Intelligence, Speech/Translation assets) must probe the capability and skip only when unavailable.
- When updating the pinned `gallery-dl` version, `galleryAllowTableMatchesThePinnedRegistry` will fail until you review `GalleryDownloader.allowedRoutes` against the new extractor registry and update its `reviewedRoutes` digest.

## Pull Requests

- Keep each pull request focused on one logical change, using imperative English Conventional Commits (`feat(video): add target-size planner`).
- Complete the pull request checklist, including how you verified the change. Explain changes to tests, tooling or acceptance criteria so maintainers can review the original failure and the new evidence.
- CI (`.github/workflows/ci.yml` → `.github/workflows/ci-toolchain.yml`) runs `make lint` on `macos-26` and verifies both newest stable Xcode 26 (`macos-26`) and Xcode 27 (`xcode-27`) using component-cached dependencies, `tar` artifacts for inter-job handoff, 5 sequential `--no-parallel` package-test shards, and separate `make build` and `make test-app` runners.
- Keep local work logs, temporary plans and experiment outputs outside the source tree. Use the pull request for review notes.
- If a product behavior or architectural decision changes, update [docs/SPEC.md](docs/SPEC.md) (including its `## Changelog`) and add the next ADR under [docs/adr/](docs/adr/README.md).
- Keep [README.md](README.md), [README.ja.md](README.ja.md), [docs/guide.md](docs/guide.md), and [CHANGELOG.md](CHANGELOG.md) (`## [Unreleased]`) in sync with user-visible changes, and localize new UI strings in English, Japanese, Simplified Chinese and Korean in the String Catalogs.

## Releasing

1. Bump `MARKETING_VERSION` (and `CURRENT_PROJECT_VERSION` if needed) in `project.yml`, and move `CHANGELOG.md`'s `Unreleased` notes under `## [<version>] - YYYY-MM-DD`.
2. Run `make lint` and `make test-device` on a physical Apple Silicon Mac and resolve any failures.
3. Push the reviewed commit to `main`. Confirm CI passes, or record full local build, lint, test and packaging evidence if hosted runners are unavailable.
4. Run **Actions → Release → Run workflow** on `main`. The workflow uses the existing **MacEase Release** identity in `MACEASE_CERT_P12_BASE64` and `MACEASE_CERT_PASSWORD`. It verifies signatures, entitlements, both checksums and the installer before creating a **draft** at the workflow commit. Download the six draft assets and verify that commit, the DMG, bundled notices and both checksums. Run the following in the checkout with the assets in `dist`.

   ```sh
   version=$(awk -F'"' '/^    MARKETING_VERSION:/ { print $2 }' project.yml)
   dmg="dist/MacEase-$version.dmg"
   (cd dist && shasum -a 256 -c "MacEase-$version.dmg.sha256" "MacEase-$version-media-tools-sources.tar.xz.sha256")
   read -r dmg_sha256 _ < "$dmg.sha256"
   scripts/stamp-installer.sh "$version" "$dmg_sha256" | cmp - dist/install.sh
   codesign --verify --strict --detached dist/install.sh.sig \
     -R='identifier "io.github.tky27.MacEase.install" and certificate leaf = H"9082dc4834d061b107dee9605c0c7fbabb5ca3c7"' dist/install.sh
   scripts/test-install-release.sh "$version" "$dmg" "$dmg_sha256"
   ```

   If Actions is unavailable, package that same commit locally with `MACEASE_SIGNING_KEYCHAIN=<unlocked-keychain> make dmg` using the existing identity, verify the same six files and upload them to a draft targeting that SHA. Ad-hoc builds are for local testing only.
5. Complete the [manual release checklist](docs/spikes.md#manual-release-checklist) on supported macOS versions using the signed draft. Publish the verified draft as latest, with tag `v<version>` targeting the tested SHA. Never rebuild between acceptance and publication or retag a published version.
6. Download the published assets anonymously, verify their checksums and installer signature, and confirm `releases/latest` resolves to `v<version>`.

## License

By contributing to MacEase, you agree that your contributions are licensed under the [MIT License](LICENSE).
