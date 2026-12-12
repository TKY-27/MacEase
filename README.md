<div align="center">

<img src="docs/images/app-icon.png" width="112" alt="MacEase app icon">

# MacEase

**English | [日本語](README.ja.md)**

**Right-click any file or folder in Finder — convert, compress, preview, edit, and clean up right where you work.**

100% on-device · Keeps originals safe by default · Instant Undo from the menu bar · Built natively for Apple Silicon (macOS 26+)

</div>

---

MacEase puts an everyday file toolkit directly inside Finder's context menu. There is no separate workspace to import files into and no cloud upload to wait on: pick an action, get a verified output beside your original (or replace via Trash), and undo anytime.

<div align="center">
<table>
<tr>
<td align="center" width="44%">
<img src="docs/images/folder-en.png" width="360" alt="MacEase inside Finder's right-click menu"><br>
<sub><b>Right inside Finder</b> — tailored actions for whatever you select</sub>
</td>
<td align="center" width="30%">
<img src="docs/images/compress-en.png" width="250" alt="Target-size compression panel"><br><br>
<img src="docs/images/activity-done-en.png" width="250" alt="Completed Activity card with Undo"><br>
<sub><b>Exact byte targets</b> — with non-intrusive progress</sub>
</td>
<td align="center" width="26%">
<img src="docs/images/menubar-en.png" width="210" alt="MacEase menu bar with Undo and Show in Finder"><br>
<sub><b>One-click Undo</b> — right from the menu bar</sub>
</td>
</tr>
</table>
</div>

## Everyday Examples

- **Jump straight into Terminal**: Right-click a folder (even one with spaces, quotes, or Japanese characters), choose **MacEase ▸ Copy Path**, and type `cd <paste>` in Terminal — paths are automatically shell-quoted when needed so they work immediately with `cd`, `open`, or `cat`.
- **Fit Discord, X, or email limits in one click**: Right-click a large screen recording or photo and pick **Compress ▸ Discord** or **X**, or set an exact megabyte budget in **Custom Size…**. Your original file stays untouched.
- **Inspect anything with Finder Preview**: Toggle **Show Finder Preview** to dock a read-only viewer flush beside Finder — syntax-highlighted code (47 languages), sortable CSV/TSV tables, Markdown, PDFs, fonts, ZIP/TAR contents, and non-native media like MKV or FLAC — without ever resizing your Finder window.
- **Trim, mark up, and redact before sharing**: Open stills or clips in **Edit Photo…** / **Edit Video…** to cut segments, remove silent pauses, draw annotations, or apply privacy-hardened redactions that scrub both covered pixels and identifying metadata.
- **Tidy up cluttered folders**: Run byte-verified **Remove Duplicates…** (never deleting the last copy), **Remove Empty Folders…**, **Analyze…**, or local Apple Intelligence **Organize…** on a messy Downloads folder, with full batch **Undo**.

See the **[User Guide & Supported Formats](docs/guide.md)** for the complete list of image, video, audio, PDF, document, archive, encryption, and media-download tools.

## Install

Requires an **Apple Silicon Mac** running **macOS 26 or later**.

1. Download `MacEase-<version>.dmg` from the [official download page](https://macease-site.pages.dev/#download) (verify its SHA-256 checksum if you like), open it, and drag **MacEase** to **Applications**.
2. Open **MacEase**. Because release builds are self-signed rather than Apple-notarized (preserving your macOS privacy permissions across updates), macOS pauses the first launch — click **Open Anyway** in **System Settings > Privacy & Security**.
3. Click **Turn On** in the Welcome window to enable the Finder extension, then right-click any file or folder in Finder and choose **MacEase**.

<details>
<summary>Install from Terminal (verifies the release certificate automatically)</summary>

Quit MacEase if it is running, then run:

```sh
(
  set -eu
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  cd "$work"
  base=https://github.com/TKY-27/MacEase/releases/latest/download
  /usr/bin/curl -qfsSL --proto '=https' --proto-redir '=https' "$base/install.sh" -o install.sh
  /usr/bin/curl -qfsSL --proto '=https' --proto-redir '=https' "$base/install.sh.sig" -o install.sh.sig
  /usr/bin/codesign --verify --strict --detached install.sh.sig \
    -R='identifier "io.github.tky27.MacEase.install" and certificate leaf = H"9082dc4834d061b107dee9605c0c7fbabb5ca3c7"' install.sh
  /bin/bash install.sh
)
```

`codesign` checks the script against the pinned release certificate before Bash runs it. The installer then verifies the DMG and app signatures and installs into `/Applications` without needing **Open Anyway**.

</details>

## Build from Source

Requires Xcode 26+ (Xcode 27 for macOS 27 features) and [Homebrew](https://brew.sh). `make bootstrap` installs any missing build tools (XcodeGen, CMake, Meson, Ninja, pkg-config, Rust 1.93+, Go, Python 3.11) and builds the pinned dependencies.

```sh
git clone https://github.com/TKY-27/MacEase.git
cd MacEase
make bootstrap     # install build tools, compile dependencies, generate project
make install-dev   # build, locally sign, and launch MacEase Dev in /Applications
make test          # run build-script, isolation, Go bridge, and Swift package tests
```

## Documentation

- **[User Guide & Supported Formats](docs/guide.md)** — everyday usage, Finder Preview, photo & video editors, conversion formats, settings, and FAQ
- **[Documentation Index](docs/README.md)** — architecture, bundled runtimes, platform measurements, and release checks
- **[Product Specification](docs/SPEC.md)** — authoritative design and behavior specification
- **[Architecture Decision Records](docs/adr/README.md)** — the reasoning behind key technical and UX choices
- **[Contributing](CONTRIBUTING.md)** — full command reference, code style, testing rules, and release checklist
- **[Security Policy](SECURITY.md)** — reporting vulnerabilities, code signing, and runtime boundaries
- **[Changelog](CHANGELOG.md)** & **[Code of Conduct](CODE_OF_CONDUCT.md)**

## License

MacEase is [MIT licensed](LICENSE). Bundled libraries, models, and isolated helper executables retain their own licenses — see **Settings > About > Third-Party Notices** and [docs/media-tools.md](docs/media-tools.md). Menu interactions take inspiration from [Flect](https://github.com/Konayukiw/Flect), implemented independently for macOS.
