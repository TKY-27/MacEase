# Base64 padding validation

Baseline: `93ebbdca18e7bc1be2e66657c4214f6854578e39`.
Candidate: `quality/base64-padding`.
Published candidate commit: `fd0ece1151b42c3921fee1d2317982c17164b90a`.
Local measurement ID: `663d7383ed0e6bbe483991071a484b782b7fbe10` (identical reviewed tree).

The documented decoder ignores ASCII whitespace and refuses malformed input.
Linux Foundation 6.2 accepts three invalid padding examples used by the current
production decoder: `====` produces one zero byte, `AA=A` produces two zero
bytes, and `AA======` produces one zero byte. Equivalent malformed quanta split
across its 1 MiB file reads also succeed. This behavior has not been reproduced
on Darwin.

The candidate tracks padding while the existing whitespace filter runs. More
than two padding characters, or non-whitespace after padding, fails. Foundation
continues validating the alphabet and decoding complete quanta; the existing
pending-byte check rejects an incomplete final quantum. Nonzero unused pad bits
remain accepted, since stricter canonicalization is outside this correction.
The grammar is described in [RFC 4648 sections 3.5 and 4](https://datatracker.ietf.org/doc/html/rfc4648#section-4).

The focused harness extracts the actual encode/decode function bodies from
the pinned baseline and the candidate. Error/localization types are stand-ins; the
FileHandle wrapper calls the same `read(upToCount:)` without Darwin's
autorelease pool. It does not exercise the engine's commit pipeline.

- 8 valid fixtures preserve ASCII whitespace and existing pad-bit acceptance.
- 8 invalid fixtures are rejected; baseline wrongly accepts three.
- 2 malformed final quanta cross 1 MiB read boundaries; baseline accepts both.
- 8 canonical payloads cover empty, tiny and chunk-boundary lengths.
- 3 trailing-whitespace cases preserve a completed padded quantum across reads.

Swift 6.2 `-O -swift-version 6 -warnings-as-errors` passes these checks. A warmed
4 MiB canonical decode timing control showed 0.276896478 s baseline and
0.260061054 s candidate; independent runs were similarly close. No throughput
improvement is claimed. Earlier separate-scan attempts were discarded after
measuring added work on valid input.

Product integration tests assert rejection, unchanged source bytes and no
committed output for seven small/boundary cases. Strict lint and diff checks
pass. The native integration suite has not run; this candidate remains held for
macOS validation.

Reproduce:

```sh
python3 verify.py PATH_TO_CANDIDATE /path/to/swiftc
```

The verifier creates generated sources, executables, and fixtures in an independent temporary directory and removes them after execution. The baseline is pinned above; use the published candidate commit for reproduction. `results.log` records the checkpoint rerun.

`Main.swift` is the hand-written validation driver; only the extracted product bodies in `Sources.swift` are generated.
