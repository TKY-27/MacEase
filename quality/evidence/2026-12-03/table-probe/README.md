# CSV delimiter probe evidence

Baseline: `93ebbdca18e7bc1be2e66657c4214f6854578e39`.
Candidate branch: `quality/preview-csv-probe`.

The candidate keeps the existing field scanner and disables value materialization
only while measuring the first record's width for delimiter selection. Parsing
displayed cells still decodes and unescapes values through the default path.

## Reproduce

```sh
python3 check.py CHECKOUT PATH_TO_SWIFTC
```

Run from this evidence directory. Replace `CHECKOUT` with the candidate
checkout path and `PATH_TO_SWIFTC` with the Swift 6.2 Linux compiler executable.
Quote either argument if it contains spaces. Git must be able to read the pinned
baseline commit from that checkout. The harness creates disposable `Sources.swift`
and `check` files beside itself; they are not included in this checkpoint.


The harness extracts the actual baseline and candidate `PreviewTable` source. It
excludes the trailing display helper that depends on the app's invisible-character
renderer. Delimiter detection, field scanning, parsing, and row metadata are
unmodified. Swift 6.2 compiles both versions together with optimization and warnings
as errors on Linux.

## Correctness

- All 37,449 strings of length zero through five over `a`, comma, semicolon, tab,
  CR, LF, quote, and `é` have identical selected delimiters and directive bodies.
- Every string is parsed using all three delimiters with two data rows and two
  columns as limits. Rows, column counts, clipping flags, and numeric-column sets
  match the baseline.
- Seven additional fixtures cover explicit directives, malformed directives,
  quoted embedded line breaks, and delimiter ties.
- The app regression verifies a larger semicolon-separated record containing
  quoted commas, tabs, escaped quotes, and line breaks still returns exact cells.

## Measurements

`results.txt` records a local Linux run. Each input is approximately 4 MiB; samples
alternate baseline/candidate order after warm-up, and report the median of seven.

| First record | Baseline | Candidate | Stage ratio |
| --- | ---: | ---: | ---: |
| One quoted field | 13.338 ms | 7.828 ms | 1.70× |
| Repeated escaped quotes | 55.640 ms | 8.656 ms | 6.43× |
| One unquoted field | 9.253 ms | 7.854 ms | 1.18× |

These measurements cover delimiter detection only. They do not measure the full
preview, AppKit rendering, or macOS performance. The native app tests and required
macOS validation remain outstanding because the Mac executor is unavailable.
