# ADR 0111: Copy Path unification, Create Icon removal, and Apple Silicon hot paths

Date: 2026-12-12
Status: Accepted

## Context

1. **Copy Path split**: ADR 0080 introduced **Copy Path** as a two-item submenu
   (`Copy Path` vs `Copy Path for Terminal`). The extra submenu level slowed down
   a frequent Finder action, and raw newline-separated paths broke whenever a
   path containing spaces, quotes, or non-ASCII characters was pasted into a
   shell command (`cd`, `open`, `cat`), whereas clean ASCII paths without shell
   metacharacters produce identical output under both modes.
2. **Create Icon overlap**: `image.iconSet` (**Create Icon** / **Make Icon**)
   overlapped with **Convert > ICO** and **Convert > ICNS**
   (`image.convert/ico`, `image.convert/icns`) while carrying bespoke Xcode
   `.appiconset` bundle generation in the everyday Finder menu.
3. **Hot-path overhead**: Profiling large Finder selections, 5,000-path URL
   requests, folder scans, streaming line transforms, syntax highlighting, and
   in-house media codecs on Apple Silicon showed avoidable Foundation URL/String
   allocations, repeated filesystem metadata syscalls, scalar pixel and audio
   loops, and linear progress/gate bookkeeping.
4. **Duplicate crypto in `media-tools`**: Building OpenSSL statically caused
   CPython's `_ssl.so` and `_hashlib.so` to embed duplicate copies of
   `libcrypto`, while unused C extensions and developer/test standard-library
   packages added several megabytes to `Contents/Resources/media-tools`.

## Decision

### 1. Single shell-quoted Copy Path command

Unify `HostCommand.copyPath` into one leaf-less Finder command (**Copy Path**,
Japanese: **パスをコピー**). Remove the `posix` and `shellQuoted` command leaves
and reject any preset on `macease://copypath`. Format selections with
`FinderPaths.shellQuoted`, leaving paths composed solely of
`[A-Za-z0-9/._-]` unquoted and wrapping any other path in single quotes with
embedded `'` escaped as `'\''`, joined by single spaces across multiple selected
items.

### 2. Retire `image.iconSet` while preserving `Convert > ICO / ICNS` and history

Remove `OperationID.imageIconSet` and its export implementation from active
operations and Finder menus. Retain **Convert > ICO** and **Convert > ICNS**
(`image.convert/ico`, `image.convert/icns`) and `.ico`/`.icns` decoding. Decode
persisted `"image.iconSet"` history entries via `BatchRecord.legacyIconSet` so
existing Activity and History records still display and support Undo.

### 3. Apple Silicon SIMD, Accelerate, and POSIX hot-path optimizations

Optimize latency-critical paths without weakening file-commit, accuracy, or
security checks:

- **Menu & request transport**: Single-pass UTF-8 `FileKind.classify`,
  zero-allocation UTF-8 `RequestPath` validation, and single-pass `RunRequest`
  query parsing.
- **Job progress & concurrency**: O(1) ring/index queue in `LaneGate`,
  `firstUnfinished` cursor in `JobEngine`, and a single `Date()` sample per
  progress snapshot.
- **Text & preview**: Zero-allocation byte-level UTF-8 validation and a raw-UTF8
  fast path in `StreamingText` line operations; single-`stat` POSIX
  `ContentSniffer`; and a zero-allocation open-addressed ASCII word hash table
  in `PreviewLanguageGrammar`.
- **Folders & duplicate checks**: POSIX `opendir`/`readdir`/`fstatat` directory
  traversal with `lstat` identity checks, and single-descriptor POSIX `pread`
  duplicate sampling.
- **Image & audio codecs**: Flat `[Int32]` Marching Squares, parallel layer
  tracing, hoisted Douglas–Peucker simplification, and zero-concatenation
  `CurveFitter` for SVG tracing; `SIMD4<UInt32>` alpha opacity scanning and
  `vImage`/`memcpy` pixel paths; `SIMD4` fast Oklab cube root, zero-allocation
  Wu splitting, parallel Hamerly k-means, flat KD-tree parallel `PaletteMapper`,
  and parallel dual-strategy `libdeflate` for 256-color PNG quantization;
  parallel multi-frame GIF encoding with fused diff/mask/bounds, zero-copy
  multi-frame quantizer sampling, and a packed 16K LZW table; shared `CIContext`
  with `vImage` RGBA-to-RGB conversion for HEIC-to-JPEG; and Float `vDSP_conv`
  true-peak with parallel per-channel ITU-R BS.1770-4 loudness metering.

### 4. Shared OpenSSL and stdlib pruning in `media-tools`

Configure OpenSSL 3.5.10 as shared libraries (`libcrypto.3.dylib` and
`libssl.3.dylib` installed into `media-tools/lib/` with `@rpath` linkage),
disable unused CPython C extensions in `Modules/Setup.local` (`_tkinter`,
`_ctypes`, `readline`, `_curses`, `_curses_panel`, `_sqlite3`, `_lzma`, `_uuid`,
`_zstd`, `_dbm`, `_ndbm`, `_remote_debugging`, and subinterpreter modules), and
prune unused standard-library packages and modules (`pydoc_data`, `unittest`,
`_pyrepl`, `venv`, `curses`, `dbm`, `sqlite3`, `ctypes`, `xmlrpc`, `wsgiref`,
`pydoc.py`, `doctest.py`, `pdb.py`, `turtle.py`) while keeping checked-hash
bytecode precompilation, all `yt-dlp` / `gallery-dl` / EJS runtime imports,
Mach-O signing verification, and QuickJS isolation probes unchanged.

### 5. Property-based and differential invariant verification

Guard the optimized implementations with `FormatInvariantPropertyTests`,
`HotPathInvariantPropertyTests`, and `PreviewTokenizerTests` ASCII word-table
equivalence checks covering Oklab `cbrt` accuracy, NEON PNG row filters across
widths and bytes-per-pixel, Hamerly and exact palette invariants, Float `vDSP`
true peak vs Double reference across arbitrary chunk splits, SVG tracing
determinism, POSIX shell-injection resistance for `FinderPaths.shellQuoted`,
byte-level UTF-8 validation vs Foundation, differential UTF-8 vs UTF-16LE line
transforms, `LaneGate` concurrency/cancellation safety, and `RequestPath`
idempotency.

## Consequences

Measured on an Apple M5 (Release build; recorded in
[`docs/spikes.md`](../spikes.md#apple-silicon-hot-paths-and-shared-openssl-media-tools-2026-12-12)):

- `text.lines.shortRecords` (100,000 lines): **0.1471 s → 0.0108 s** (13.7× faster)
- `formats.svg.trace8` (512×512): **0.0382 s → 0.0047 s** (8.1× faster)
- `folder.analysis` (1,000 files + 100 empty): **0.1650 s → 0.0289 s** (5.7× faster)
- `formats.pixelBuffer.isOpaque` (20× 3 MP): **0.0230 s → 0.0042 s** (5.5× faster)
- `Parse 5000 paths`: **0.0170 s → 0.0040 s** (4.25× faster)
- `Menu for 1000 items`: **0.0160 s → 0.0040 s** (4.0× faster)
- `services.applicableEntries` (249×1,000): **0.00168 s → 0.00044 s** (3.8× faster)
- `text.convert.batchEligibility` (1,000 rejected): **0.2141 s → 0.0639 s** (3.35× faster)
- `engine.progress.largeBatch` (204,000 events): **0.1445 s → 0.0508 s** (2.85× faster)
- `formats.png.quantize256` (0.8 MP alpha): **0.5654 s → 0.2105 s** (2.69× faster)
- `formats.gif.encode` (12× 640×480): **0.0822 s → 0.0392 s** (2.10× faster)
- `folder.duplicateSamples` (50×4 MB / 1,000×128 B): **7.06 ms / 24.0 ms → 3.83 ms / 13.1 ms** (1.85× / 1.83× faster)
- `formats.loudness` (60 s 48 kHz stereo): **0.0260 s → 0.0168 s** (1.55× faster)
- `12 MP HEIC to JPEG`: **0.1170 s → 0.0780 s** (1.50× faster)
- `media-tools` bundle size: `lib-dynload` **14.1 MB → 5.1 MB** (−63.6%),
  `lib/python3.14` **52.7 MB → 41.6 MB** (−21.0%), total `media-tools`
  **83.5 MB → 77.7 MB** (−5.66 MiB net), with all 63 Mach-O signatures and JS
  isolation checks passing.

Trade-offs:

- Selecting a folder or file with spaces or non-ASCII characters and choosing
  **Copy Path** now places single-quoted shell-safe text on the clipboard rather
  than an unquoted path, while plain ASCII paths (`[A-Za-z0-9/._-]`) remain
  unquoted. Multi-item selections are space-separated instead of newline-joined.
- Generating Xcode `AppIcon.appiconset` folders from Finder is no longer offered;
  `.ico` and `.icns` single-file icon conversions remain in **Convert**.
