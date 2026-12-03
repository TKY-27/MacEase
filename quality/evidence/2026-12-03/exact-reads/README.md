# Exact container reads

Baseline: `93ebbdca18e7bc1be2e66657c4214f6854578e39`.
Published candidate: `quality/exact-container-reads`,
`5d52adfd1a693439d09e9074b114ff366d72d6f5`.
Local measurement commit: `3b586c6d842754399f4a1f5a76e05bfd1a63878c`
(identical product tree).

With `origin` pointing to `https://github.com/TKY-27/MacEase`, prepare a
separate candidate checkout:

```sh
git fetch origin 5d52adfd1a693439d09e9074b114ff366d72d6f5
git worktree add --detach /path/to/exact-reads 5d52adfd1a693439d09e9074b114ff366d72d6f5
```

Use that directory as `CHECKOUT` below.

Run `python3 verify.py CHECKOUT SWIFT [baseline|candidate]` with Swift 6.2.
`CHECKOUT` must contain the candidate's test file and the baseline Git object;
`SWIFT` is the path to the Swift executable. Python 3 and Git are required.
Baseline mode intentionally exits nonzero when the regression test fails.
The temporary package compiles the complete, unmodified `FileIO.swift` and
`FormatError.swift`, plus the candidate's complete `RandomAccessFileTests`.
The only Linux adapters are an autoreleasepool passthrough and a temporary-URL
test fixture. There are no external Swift package dependencies.

Baseline fails the truncated 1,048,577-byte read: no error is thrown. The
1,048,576-byte truncated control and both complete-read cases pass. Candidate
passes both test functions / all four parameterized cases. Both compile with
warnings as errors. Changed Swift files pass strict Swift formatting lint;
`git diff --check` passes.

This verifies the exact-read contract on Linux. Full Formats package tests and
macOS runtime execution remain unrun. Other demuxer validation is unchanged.

Two independent reviewers (`audit_core`, `audit_app`) inspected the final
source/test diff and independently reproduced the baseline failure and candidate
success. Neither found a blocking issue. These are agent reviews, not GitHub
approval reviews or native runtime verification.
