# Maintaining the HatchZip helper

MacEase can reclaim archive space during extraction. The original bytes may
already be gone when a later entry fails. Review [ADR 0040](adr/0040-hatchzip-durable-extraction.md)
before changing checkpoint order or resume behavior. [SPEC §8.5](SPEC.md#85-archives)
defines eligible formats and [ADR 0083](adr/0083-in-process-archive-filters-and-legacy-names.md)
covers the separate legacy-name path.

## Updating the helper

1. Pin the upstream commit, checksum and license files in [deps.lock](../Vendor/deps.lock).
   Keep UnRAR disabled in [Cargo.toml](../Native/HatchZip/Cargo.toml).
2. Rebase the [MacEase patch](../Vendor/patches/hatchzip-core-macease.patch).
   Check exclusive output creation, absolute-path refusal, case and Unicode
   collisions, quarantine propagation, `fsync` before each checkpoint and the
   durable finishing state before upstream releases the last archive bytes.
3. Run `scripts/build-hatchzip.sh`. It patches a fresh source tree and builds
   with the committed Cargo lockfile. Review the resolved arm64 crate licenses
   and `Vendor/build/hatchzip-third-party.txt`, including both Zstandard notices.
   Regenerate the combined notices with `scripts/generate-notices.sh`.

## Recovery checks

Run `python3 scripts/test-hatchzip.py Vendor/build/macease-hatchzip` for format,
path, quarantine, split-volume and pause/resume checks. Use a debug helper for
crash injection with `MACEASE_HATCH_VERIFY_TEST=1 MACEASE_HATCH_CRASH_TEST=1`.
The [Rust wrapper](../Native/HatchZip/src/main.rs) keeps folder attributes in
the private session until completion. If that record disappears after all
payloads are durable, extraction must succeed with a warning in Activity.
Verify the host integration with `HatchExtractionTests`.
