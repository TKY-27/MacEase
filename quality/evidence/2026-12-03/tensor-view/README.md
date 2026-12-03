# Checkpoint tensor views

Baseline: `93ebbdca18e7bc1be2e66657c4214f6854578e39`.
Published candidate: `quality/ai-tensor-view`,
`ef968e2661e9a74841d3fa22ab4904696c50703e`.
Local measurement commit: `f22fd853be1229e4cc93b8c0d3aabf5404a1cb0f`
(identical product tree).

With `origin` pointing to `https://github.com/TKY-27/MacEase`, prepare a
separate candidate checkout:

```sh
git fetch origin ef968e2661e9a74841d3fa22ab4904696c50703e
git worktree add --detach /path/to/tensor-view ef968e2661e9a74841d3fa22ab4904696c50703e
```

Use that directory as `CHECKOUT` below.

The production change adds `memoryview(...)` around the checkpoint bytes before
slicing them for NumPy. Byte slicing allocates a copy; slicing the memory view
retains the immutable original buffer. The bounds, float dtype, shape validation
and read-only behavior remain the same. No downloaded or shipped file changes.

## Reproduce

Use Python 3.11 or 3.12 with NumPy 1.26.4 and ONNX 1.17.0, plus Git.
`CHECKOUT` must contain the candidate build script and the baseline Git object.
Put the following two existing
`Vendor/ai-audio.lock` downloads in an asset directory, then run:

```sh
python verify.py CHECKOUT ASSET_DIRECTORY
```

| Filename | SHA-256 |
| --- | --- |
| `2stems.tar.gz` | `f3a90b39dd2874269e8b05a48a86745df897b848c61f3958efc80a39152bd692` |
| `sherpa-onnx-spleeter-2stems.tar.bz2` | `e26401d9c1801f43c0229731d78d32c2e80085e3aceedeb25f29d2de5fa68ca2` |

The verifier checks both hashes before reading the archives. It extracts and
executes the real parser/tensor functions and real checkpoint-to-ONNX comparison
loop from each build script, changing only the temporary file locations. Both
implementations exactly match all 70 arrays per stem (140 per implementation).
The existing convolution transpose and Identity aliases remain exercised.

Twelve synthetic cases compare exact bytes, shape, dtype, writeability and error
types across scalars, matrices, offsets, empty buffers, empty slices past EOF,
special float values, fractional float byte sizes, reshape mismatches, truncated
slices, wrong tensor type and wrong shard. The baseline's slice-clamping behavior
is preserved rather than changed as part of a performance edit.

## Measurement

Python 3.12.16 / NumPy 1.26.4 / ONNX 1.17.0 on Linux x86_64. One warm-up round,
then eight samples in alternating order, measured with `tracemalloc` active.
Only construction of the largest actual checkpoint tensor is measured.

| Tensor | Bytes | Baseline seconds | Candidate seconds | Baseline traced peak | Candidate traced peak |
| --- | ---: | ---: | ---: | ---: | ---: |
| `conv2d_transpose_6/kernel` | 13,107,200 | 0.000624304 | 0.000031272 | 13,107,889 B | 1,204 B |

The candidate shares memory with the original checkpoint; the baseline does not.
These are incremental traced Python/NumPy allocations, not process RSS, peak app
memory, model inference latency or complete build timing. Native inference,
macOS packaging and signing were not run. Production's existing exact numerical
checks remain in place.

`bash -n scripts/build-ai-audio.sh` and `git diff --check` pass. No NumPy
dependency was added to generic build-script tests.

Two independent reviewers (`audit_core`, `audit_app`) inspected the final
one-line production diff and independently ran all real-asset checks, synthetic
cases and measurement. Neither found a blocking issue. Their traced peaks
matched this run; these are agent reviews, not GitHub self-approval reviews.
