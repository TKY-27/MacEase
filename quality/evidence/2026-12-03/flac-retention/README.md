# FLAC metadata retention

Baseline: `93ebbdca18e7bc1be2e66657c4214f6854578e39`.
Published candidate: `quality/flac-metadata-retention`,
`3dcb16e18bf4271695e16c9b5076405e09f0b783`.
Local measurement commit: `bf1f12f58ee7d935b5606ceb13087aad8173dc18`
(identical product tree).

With `origin` pointing to `https://github.com/TKY-27/MacEase`, prepare a
separate candidate checkout:

```sh
git fetch origin 3dcb16e18bf4271695e16c9b5076405e09f0b783
git worktree add --detach /path/to/flac-retention 3dcb16e18bf4271695e16c9b5076405e09f0b783
```

Use that directory as `CHECKOUT` below.

Run with Swift 6.2 and an installed FFmpeg validation executable on PATH:

```sh
python3 verify.py CHECKOUT /path/to/swift
```

Python 3, Git, and a POSIX host supporting `fork`/`wait4` are required.
`CHECKOUT` must contain the candidate source/tests and the baseline Git object.
The separate initial investigation runs with
`python3 baseline.py CHECKOUT /path/to/swiftc`; it writes generated files
beside that script. The primary `verify.py` uses temporary directories.

Each invocation creates independent temporary build/fixture directories.
The comparison pins every baseline source and the original audio fixture to
the baseline commit. No network transfers or native libraries are needed.

## Change

Both metadata entry points previously retained every metadata payload until
the scan ended. This included padding that neither caller consumes.
The internal reader now accepts an optional retained-body type set. `tags`
requests comments and pictures; `unpreservedStreams` needs only descriptors.
The default remains full-body retention for existing callers.

Every body is still read exactly and STREAMINFO is still validated before
discarding. Block types, order, and frame offsets are unchanged. The loop
uses existing `readChunk` so Darwin autoreleased read buffers drain, as
already documented in `docs/spikes.md`. There is no seek-based validation
shortcut or new format limit.

## Execution coverage

The harness compiles the actual `FLACBlock` and `FLACMetadata` declarations,
their complete metadata codecs, and supporting types. It omits only the
unrelated libFLAC writer. On Linux it uses an identity localization initializer
and a passthrough autorelease-pool adapter; parsing, body retention, and both
measured metadata entry points are unchanged.

The actual added Swift Testing file passes: four tests, including a two-case
parameterized test. It checks default full-byte reconstruction, retained body
selection, descriptor order and offsets, padded-file tag/omission outputs,
rejection of truncated discarded padding, and STREAMINFO validation despite
discarding its body.

Large fixtures preserve every audio-frame byte and existing metadata body of
the repository's `ffmpeg-flac.flac`. They append legal 4 MiB PADDING blocks,
adjusting only the last-block flags. FFmpeg successfully decodes all complete
fixtures. A separate complete fixture containing another picture, a cue sheet,
and an application block produces the same tags and the same attachment,
chapter, and unknown-stream omission set in both versions.

No FFmpeg implementation is copied or included in MacEase by this change.
The executable is used only for independent fixture validation.

## Linux memory result

Each entry point runs in a fresh child process. Python `wait4` records the
Linux kernel peak resident set size, in KiB, for that specific child.

| Added padding | Tags baseline | Tags candidate | Omission baseline | Omission candidate |
| --- | ---: | ---: | ---: | ---: |
| 0 MiB | 17,008 KiB | 17,004 KiB | 16,416 KiB | 16,532 KiB |
| 16 MiB | 33,268 KiB | 21,016 KiB | 33,028 KiB | 20,716 KiB |
| 64 MiB | 82,376 KiB | 21,100 KiB | 82,180 KiB | 20,680 KiB |
| 128 MiB | 148,104 KiB | 21,096 KiB | 147,860 KiB | 20,672 KiB |

Every tag field and complete artwork byte sequence matches, as do omission
sets and the tested rejection results. Only one discarded padding body is
retained at once; requested metadata bodies and block descriptors remain.

These are Linux metadata-stage measurements, not Darwin application memory
acceptance. Native Mac package/integration tests and peak-memory validation
remain required. `baseline.py` and `baseline-results.log` preserve the initial
investigation; `verify.py` and `results.log` contain the candidate comparison.
`app-review-results.log` and `core-review-results.log` record independent runs.

Independent reviewers `audit_core` and `audit_app` inspected the final source
and tests and separately reran the verifier, strict lint, and diff checks.
Both approved with no findings; their 128 MiB candidate peaks remained around
20.2–20.5 MiB. No native acceptance result is claimed.
