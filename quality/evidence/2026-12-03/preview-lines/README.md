# Preview line-offset validation

Baseline: `93ebbdca18e7bc1be2e66657c4214f6854578e39`.
Candidate branch: `quality/preview-line-scan`.

The existing rendering pass copied the whole rendered text into an array of
UTF-16 units just to collect line offsets. The candidate iterates the same UTF-16
view with one-unit lookahead. A CRLF contributes a single offset after LF;
other CR and LF units each contribute their ending offset. Surrogate pairs
retain their two-unit offset, and empty input still has line start zero.

```sh
python3 check.py CHECKOUT PATH_TO_SWIFTC
```

Run from this evidence directory. Replace `CHECKOUT` with the candidate
checkout path and `PATH_TO_SWIFTC` with the Swift 6.2 Linux compiler executable.
Quote either argument if it contains spaces. Git must be able to read the pinned
baseline commit from that checkout. The harness creates disposable `Sources.swift`
and `check` files beside itself; they are not included in this checkpoint.


The harness extracts both complete loop bodies from actual source files. It
requires equality over every length-zero-through-six string made from A, CR,
LF, an emoji and a combining sequence (19,531 total). It also compares the full
outputs for approximately 4 MiB of ASCII, mixed newline text and emoji.

Timing uses one warmup and seven alternating samples of each implementation.
`results.txt` records medians for only this loop, on Linux. The removed array
has 8 MiB of element storage for 4 MiB of ASCII input; this is an allocation
calculation, not an application memory or RSS measurement. No native app,
TextKit or macOS performance claim is made.

The app regression test adds eleven explicit output cases, including empty
text, each two-character CR/LF pairing, consecutive/trailing CR, surrogate pairs
and combining marks. App-hosted execution still requires a Mac.
