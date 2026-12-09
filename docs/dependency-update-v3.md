# v3.0.0 Dependency Update Review (2026-11-14)

> [!NOTE]
> **Historical point-in-time record** captured for the MacEase `v3.0.0` release (`2026-11-14`). Later releases updated several pins — check `Vendor/deps.lock` and `Vendor/media-tools.lock` (for example, `yt-dlp 2026.11.23` and `gallery-dl 1.32.20`) for current versions.

## Reviewed Releases & Decisions (2026-11-14)

| Dependency | Stable release on 2026-11-14 | v3.0.0 pin | Decision |
| --- | --- | --- | --- |
| [HatchZip](https://github.com/xevrion/hatchzip/releases/tag/v0.1.10) | `0.1.10` (`2026-11-10`) | `0.1.10` | Upgrade isolated `hatchzip-core` helper from `0.1.9` |
| [yt-dlp](https://pypi.org/project/yt-dlp/) | `2026.10.26` | `2026.10.26` | Keep existing source pin *(later updated in `Vendor/media-tools.lock`)* |
| [gallery-dl](https://pypi.org/project/gallery-dl/) | `1.32.19` | `1.32.19` | Keep existing source pin *(later updated in `Vendor/media-tools.lock`)* |
| [yt-dlp-ejs](https://pypi.org/project/yt-dlp-ejs/) | `0.8.0` | `0.8.0` | Keep existing source and wheel pins |

[RustXNG](https://github.com/sahenjp/RustXNG) (`AGPL-3.0` metasearch service) had no reference in the repository and was not added.

## HatchZip `0.1.10` Compatibility & Licensing

- Tag `v0.1.10` resolves to commit `e56b4ceca0d28e967ce04834895e693c84a2a7a0` (tarball SHA-256 `4db5d76a8ea69a111c9f9630ae80b28e6af7c9f2f18fa5db7dd727f3ccf7bb02`, `MIT OR Apache-2.0`).
- Adapted `Vendor/patches/hatchzip-core-macease.patch` to keep checkpoint `fsync`, quarantine propagation, strict path checks, and UnRAR disabled.
- Wired HatchZip's folder-metadata side file into the private session directory and mapped upstream completion warnings into Swift's `ItemWarning` Activity notes.
- Verified with `cargo metadata` that all resolved arm64 macOS crates use permissive licenses and are included in generated third-party notices.

## Verification Recorded on 2026-11-14

- `scripts/build-hatchzip.sh` and `python3 scripts/test-hatchzip.py Vendor/build/macease-hatchzip` passed across all supported formats, split volumes, quarantine, Unicode folding (`straße.txt` / `STRASSE.txt`), and crash/resume cases.
- Focused `HatchExtractionTests` (6/6), `cargo fmt --check`, and `git diff --check` passed.
- One transient parallel-load failure in `ArchiveBrowserSessionTests.closingDuringActivePreviewStopsWritingAndCleansStaging` (unrelated Swift `ArchiveBrowserZIP` code) led to sequential package test execution in [ADR 0060](adr/0060-sequential-package-acceptance.md) and passed in full `v3.0.0` validation ([v3.0.0-validation.md](v3.0.0-validation.md)).
