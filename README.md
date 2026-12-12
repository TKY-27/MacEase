<div align="center">

<img src="docs/images/app-icon.png" width="112" alt="MacEase app icon">

# MacEase

**English | [日本語](README.ja.md)**

Convert, compress, edit, preview, and organize files straight from Finder's right-click menu — locally on your Mac.

</div>

---

Requires an **Apple Silicon Mac** running **macOS 26 or later**.

## Install

1. Download `MacEase-<version>.dmg` from the [official download page](https://macease-site.pages.dev/#download) (verify its SHA-256 checksum if you like), open it, and drag **MacEase** to **Applications**.
2. Open **MacEase**. Because release builds are self-signed rather than Apple-notarized, macOS pauses the first launch — click **Open Anyway** in **System Settings > Privacy & Security**.
3. Click **Turn On** in the Welcome window to enable the Finder menu, then right-click any file or folder in Finder and choose **MacEase**.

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
- **[Documentation Index](docs/README.md)** — architecture, bundled runtimes, platform measurements and release checks
- **[Product Specification](docs/SPEC.md)** — authoritative design and behavior specification
- **[Architecture Decision Records](docs/adr/README.md)** — the reasoning behind key technical and UX choices
- **[Contributing](CONTRIBUTING.md)** — full command reference, code style, testing rules, and release checklist
- **[Security Policy](SECURITY.md)** — reporting vulnerabilities, code signing, and runtime boundaries
- **[Changelog](CHANGELOG.md)** & **[Code of Conduct](CODE_OF_CONDUCT.md)**

## License

MacEase is [MIT licensed](LICENSE). Bundled libraries, models, and isolated helper executables retain their own licenses — see **Settings > About > Third-Party Notices** and [docs/media-tools.md](docs/media-tools.md). Menu interactions take inspiration from [Flect](https://github.com/Konayukiw/Flect), implemented independently for macOS.
