# Duplicate metadata reads

Baseline: `93ebbdca18e7bc1be2e66657c4214f6854578e39`.
Candidate: `quality/duplicate-metadata-reads`.
Published candidate commit: `fbc4ef357658128d50d187f720d9ddbaa0a20ccd`.
Local measurement ID: `0cfb6d6ef20e164496667da2843fe3fc733558a3` (identical reviewed tree).

`DuplicateScanner.groups` fetched modification dates for every filtered file,
even with the date-matching setting disabled. The candidate moves that existing
lookup into its setting branch. Hashing, byte comparison, ordering, filters and
date precision are unchanged.

The harness extracts the complete candidate-key grouping stage from current
source and the pinned baseline; model/error declarations are reduced to the fields
used by that stage. It creates 16,000 real files and compares complete groups
with date matching disabled and enabled. URLs are fresh for each timing sample.
One warmup and five alternating samples are measured with Swift 6.2 `-O` and
warnings as errors on Linux.

| Setting | Baseline median | Candidate median |
| --- | ---: | ---: |
| Date matching disabled | 0.672008803 s | 0.002992090 s |
| Date matching enabled | 0.666728452 s | 0.656024631 s |

These are grouping-stage times, not total scan or macOS timings. The default
stage avoids 16,000 unused `resourceValues` calls. System-call tracing was
unavailable (`ptrace` denied), so no syscall count is claimed.

A missing-path control records the incidental error difference explicitly:
enabled date matching still throws; disabled date matching no longer requests
the unused metadata. Files that require hashing still use the existing throwing
file reader. The optimization is not an assurance of a filesystem snapshot.

The product regression exercises all three same-content files with dates in
two whole seconds, checking both setting values. Strict Swift lint and
`git diff --check` pass. Native `FolderFilterTests` and the package suite have
not run; this candidate remains held for macOS validation.

Reproduce:

```sh
python3 verify.py PATH_TO_CANDIDATE /path/to/swiftc
```

The verifier creates generated sources, executables, and fixtures in an independent temporary directory and removes them after execution. The baseline is pinned above; use the published candidate commit for reproduction. `results.log` records the checkpoint rerun.
