# HatchZip Core Helper (`macease-hatchzip`)

> [!NOTE]
> Originally recorded during the v3.0.0 update to `hatchzip-core` `0.1.10` (`2026-11-14`), updated with current Zstandard crate pins (`zstd-sys` `2.2.0` / Zstandard `1.6.0`). For product behavior and the CP932 legacy-name fallback route, see [SPEC.md](SPEC.md) section 8.5 and [ADR 0083](adr/0083-in-process-archive-filters-and-legacy-names.md).

## Pin & Format Scope

- **Upstream release**: [`hatchzip` `v0.1.10`](https://github.com/xevrion/hatchzip/releases/tag/v0.1.10) (`2026-11-10`), commit `e56b4ceca0d28e967ce04834895e693c84a2a7a0`
- **Source archive**: [`codeload.github.com/xevrion/hatchzip/tar.gz/e56b4cec…`](https://codeload.github.com/xevrion/hatchzip/tar.gz/e56b4ceca0d28e967ce04834895e693c84a2a7a0), SHA-256 `4db5d76a8ea69a111c9f9630ae80b28e6af7c9f2f18fa5db7dd727f3ccf7bb02` (pinned in `Vendor/deps.lock`)
- **Format scope**: Local ZIP, 7z, TAR, `tar.gz`/`tgz`, and numbered `.zip.NNN` / `.7z.NNN` / `.tar.gz.NNN` split volumes. `tar.xz` is rejected and UnRAR stays disabled via `default-features = false` in `Native/HatchZip/Cargo.toml`.

## Safety & Patch Integration

- **Preflight & path folding**: `0.1.10` compares archive paths under filesystem case/Unicode normalization folding and refuses collisions or unsupported 7z methods before touching archive bytes, keeping `0.1.9`'s protections against dot-only names, hard-linked volumes, and unverified on-disk outputs.
- **MacEase patch (`Vendor/patches/hatchzip-core-macease.patch`)**: Preserves an exclusive output directory, stricter absolute-path rejection for ZIP/TAR entries, quarantine propagation and `fsync` before each checkpoint, and a `finishing` manifest written before upstream reclaims final archive bytes.
- **Folder metadata warning**: The Rust wrapper (`Native/HatchZip/src/main.rs`) stores HatchZip's folder-attribute side file inside its private session and restores folder permissions and modification times at completion. If that side file is missing after all payload files are durable, extraction still succeeds and forwards an `ItemWarning` to Activity.
- **Clean source preparation**: `scripts/build-hatchzip.sh` unpacks and patches into a fresh temporary directory on every build before atomically swapping `Vendor/src/hatchzip-<revision>` and building with `cargo build --release --locked`.

## Dependencies & Licensing

- Core license: `MIT OR Apache-2.0` (both `LICENSE-MIT` and `LICENSE-APACHE` are copied into generated notices).
- Resolved `aarch64-apple-darwin` crates (`Native/HatchZip/Cargo.lock`) are strictly permissive — zero GPL, LGPL, AGPL, or UnRAR crates — including `zstd 0.14.5`, `zstd-safe 8.4.0`, and `zstd-sys 2.2.0` (bundling Zstandard `1.6.0` with both BSD-3-Clause and BSD-2-Clause notices), plus `unicode-normalization 0.1.26`, `tinyvec 1.13.3`, and `lzma-rust2`.

## Verification Summary

- `scripts/build-hatchzip.sh` compiles the release binary (`Vendor/build/macease-hatchzip`), signs it, and generates `Vendor/build/hatchzip-third-party.txt`.
- `python3 scripts/test-hatchzip.py Vendor/build/macease-hatchzip` exercises ZIP, TAR, `tar.gz`, 7z, split volumes, strict path checks, passwords, corruption, expansion caps, hard links, quarantine, case/Unicode collisions (`straße.txt` vs `STRASSE.txt`), and pause/resume recovery.
- Debug crash-injection runs (`MACEASE_HATCH_VERIFY_TEST=1 MACEASE_HATCH_CRASH_TEST=1`) verify output integrity and `before-folders` warning recovery.
