# Bundled Media Tools (`media-tools`)

MacEase's own source code is MIT licensed. For web media downloads, local MP3 encoding, and decoding legacy local media formats into verified staging intermediates, MacEase launches independent executables from `Contents/Resources/media-tools/bin` — never linking GPL or LGPL code into the application.

## Role & Licensing Boundaries

| Component | Pinned version & license | Role in MacEase |
| --- | --- | --- |
| **FFmpeg & ffprobe** | `9.0.3` (`LGPL-2.1-or-later`, built without `--enable-gpl` or `--enable-nonfree`) | Merges/converts downloaded streams (`SPEC.md` §22), encodes local MP3s over a PCM pipe without temp files (§23), and decodes non-native local inputs into verified staging intermediates without ever writing final user outputs (§25.3, [ADR 0082](adr/0082-staged-ffmpeg-decode-fallback.md)) |
| **LAME** | `3.100` (`LGPL-2.0-or-later`) | Shared `libmp3lame` encoder used by `ffmpeg` ([ADR 0053](adr/0053-audio-preservation-and-editing-stability.md)) |
| **CPython + OpenSSL** | Python `3.14.10` (`PSF-2.0`) + OpenSSL `3.5.10` (`Apache-2.0`) | Private isolated interpreter (`python3 -I -B`, using macOS `/etc/ssl/cert.pem`) so users never need Homebrew or system Python |
| **yt-dlp + yt-dlp-ejs** | `2026.11.23` (`Unlicense` sdist) + `0.8.0` (`Unlicense+MIT+ISC`) | Video/audio download analysis and native HTTP/HLS/DASH transfer with offline JS challenge bundles |
| **QuickJS-NG (`qjs`)** | `0.18.0` (`MIT`, solver-only patch) | Evaluates EJS player challenges with zero file, process, environment, or network APIs ([ADR 0074](adr/0074-smaller-bundled-runtimes.md)) |
| **gallery-dl** | `1.32.20` (`GPL-2.0-only`, unmodified CLI) + `requests 2.34.2` stack | Separate subprocess for single-post/album image downloads ([ADR 0057](adr/0057-local-toolkit-and-release.md)); never linked into MacEase |
| **Codec libraries** | `dav1d 1.5.5` (`BSD-2-Clause`), `libvpx 1.17.0` (`BSD-3-Clause`), `opus 1.6.1` (`BSD-3-Clause`) | AV1 decoding, VP8/VP9, and Opus support for `ffmpeg` |

FFmpeg and LAME build as shared libraries with relative `@loader_path` install names, so users can substitute compatible modified builds (ad-hoc re-signing may be needed for macOS code validation) without relinking MacEase.

## Building the Runtime

On an Apple Silicon Mac with Xcode Command Line Tools, CMake, Meson, Ninja, and `pkg-config`:

```sh
scripts/build-media-tools.sh          # reuses verified build when .stamp matches
scripts/build-media-tools.sh --force  # forces a clean rebuild and regenerates the source archive
```

What the build does:

1. Verifies every source archive against SHA-256 pins in `Vendor/media-tools.lock`.
2. Builds trimmed CPython (omitting `tkinter`, `idlelib`, `ctypes`, database/LZMA/zstd modules, `ensurepip`, and test suites) and precompiles hash-checked bytecode for `yt-dlp` startup and YouTube extraction while retaining all `.py` sources.
3. Builds `ffmpeg` and `ffprobe` using VideoToolbox H.264/HEVC/AAC, Secure Transport TLS (no OpenSSL link in FFmpeg), `libvpx`, `dav1d`, `libopus`, `libmp3lame` (with `Vendor/patches/lame-media-tools-export.patch` removing the dead `lame_init_old` symbol export), and native PCM/FLAC codecs.
4. Builds the static arm64 solver-only `qjs` binary, strips local/debug symbols from native binaries while keeping dynamic exports, signs nested Mach-O code, and runs `scripts/verify-js-isolation.py`.

At runtime, MacEase invokes `python3 -I -B -m yt_dlp` and `python3 -I -B -m gallery_dl` with user configs, plugins, interactive auth, and self-updates disabled. Local fallback decoding further restricts `ffmpeg`/`ffprobe` with `-protocol_whitelist file`, an explicit `-format_whitelist`, disabled QuickTime external references, clean `HOME`/`TMPDIR` staging, and watchdog timeouts.

## QuickJS-NG Solver Isolation

Stock QuickJS exposes filesystem, process, and worker primitives through `quickjs-libc`. MacEase omits `quickjs-libc` completely via `Vendor/patches/quickjs-solver-only.patch` and `Vendor/patches/quickjs-solver.c`:

- Accepts only `--script FILE`, `--help`, and `--version`; reads and closes the caller's mode-`0600` staged script before evaluating any JavaScript.
- Installs `console.log` as the sole host callback alongside standard ECMAScript intrinsics, base64 helpers, promises, and clocks — no `std`/`os`/`bjson` modules, no module loader, no dynamic or static `import`, no `--std`, and no JIT entitlement.
- This is an **API capability boundary** (not an OS sandbox or CPU/memory quota).

`make test` and `scripts/build-media-tools.sh` run `scripts/verify-js-isolation.py` against `Tests/JavaScriptIsolation/capabilities.js` to confirm that file read/write, directory enumeration, process spawning, loopback HTTP, environment reads, module imports, `bjson`, workers, and unexpected globals are all denied.

<details>
<summary>Solver latency observation (2026-11-24)</summary>

Single-run `_run_js_runtime` timings (cache off, network excluded) across three YouTube format-18 downloads with identical output SHA-256 hashes:

| Video ID | Node 26.13.1 | Stock QuickJS-NG 0.18.0 | Solver-only QuickJS-NG 0.18.0 |
| --- | ---: | ---: | ---: |
| `jNQXAC9IVRw` | 0.873 s | 3.119 s | 3.051 s |
| `aqz-KE-bpKQ` | 0.871 s | 3.572 s | 3.177 s |
| `M7lc1UVf-VE` | 0.819 s | 2.999 s | 2.837 s |

QuickJS-NG trades ~2 s of one-time solver CPU time for eliminating Node's large binary and its JIT Hardened Runtime exception.

</details>

## Corresponding Source Archive

Every build produces `Vendor/build/media-tools-sources.tar.xz` (plus `.sha256`), bundling all pinned upstream tarballs, `Vendor/media-tools.lock`, `scripts/build-media-tools.sh`, patches, `verify-js-isolation.py`, `LICENSE`, and this document (also copied to `Contents/Resources/media-tools/BUILD.md`).

- `make dmg` verifies the archive's SHA-256 and publishes `MacEase-<version>-media-tools-sources.tar.xz` alongside the DMG on every GitHub Release. If this file or any build input changes after the last media-tools build, rerun `scripts/build-media-tools.sh --force` before packaging.
- **Rebuilding from the release tarball**: Extract `MacEase-<version>-media-tools-sources.tar.xz`, copy `sources/*` into `Vendor/src/media-tools/` inside that extracted layout, and run `scripts/build-media-tools.sh`.

Upstream references: [yt-dlp](https://github.com/yt-dlp/yt-dlp) · [yt-dlp EJS wiki](https://github.com/yt-dlp/yt-dlp/wiki/EJS) · [gallery-dl](https://github.com/mikf/gallery-dl) · [FFmpeg legal](https://ffmpeg.org/legal.html) · [QuickJS-NG v0.18.0](https://github.com/quickjs-ng/quickjs/tree/v0.18.0) · [CPython 3.14 configure](https://docs.python.org/3.14/using/configure.html)

## Bundle Size Inspection

```sh
scripts/measure-bundle-size.py /path/to/MacEase.app /path/to/MacEase.dmg
```

Reports logical bytes and allocated disk blocks (`st_blocks × 512`) per component without double-counting hard links or following symlinks.
