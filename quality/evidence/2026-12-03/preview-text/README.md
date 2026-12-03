# Preview text detection validation

Baseline: `93ebbdca18e7bc1be2e66657c4214f6854578e39`.
Candidate branch: `quality/preview-text-detection`.

`PreviewTextSource` already detects and decodes the entire retained input during
initialization, but formerly kept only its encoding. Automatic rendering ran the
same detector again. The candidate keeps the detector's immutable `Result`,
returning its original text or error for automatic decoding. Explicit encoding
choices still decode the retained bytes independently.

Run with a checkout containing the candidate and a Swift 6.2 compiler:

```sh
python3 check.py CHECKOUT PATH_TO_SWIFTC
```

Run from this evidence directory. Replace `CHECKOUT` with the candidate
checkout path and `PATH_TO_SWIFTC` with the Swift 6.2 Linux compiler executable.
Quote either argument if it contains spaces. Git must be able to read the pinned
baseline commit from that checkout. The harness creates disposable `Sources.swift`
and `check` files beside itself; they are not included in this checkpoint.


The harness reads the actual baseline and candidate source bodies, and the
complete current `TextEncoding.swift`. It adapts Darwin read calls to Glibc,
removes the app module import, and replaces localized titles with plain strings.
Minimal stand-ins provide unused engine settings/error types and filesystem
trust metadata. It does not emulate AppKit, Apple encodings or macOS security.
Generated `Sources.swift` and `check` are disposable, not product changes.

Fourteen byte fixtures cover empty, ASCII, multilingual UTF-8, UTF-8 BOM,
Shift-JIS, UTF-16/32 endianness, truncated encoded tails and invalid controls.
Every one of the sixteen encoding modes must return identical strings or
identical described errors, for 224 comparisons. Real-file read/replacement
checks ensure the original source retains its read snapshot while a new source
sees new contents.

The timing measures source initialization plus one automatic decode and encoding
access for 4 MiB of ASCII, using one warmup and seven alternating samples per
implementation. It measures the detection stage on Linux, not Finder Preview
load time or Mac performance. Results are in `results.txt`.

Normal source rendering shares the detected String's storage. Explicit alternate
encodings or rich transformed renders can retain the automatic text as well;
this is a CPU optimization with a bounded retention trade-off, not a claimed
memory reduction. The new app regression tests and the app-hosted/native gates
still need a Mac before PR acceptance.
