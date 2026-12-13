<div align="center">

<img src="docs/images/app-icon.png" width="112" alt="MacEase app icon">

# MacEase

**English | [日本語](README.ja.md)**

**Convert, compress, and edit files with a right-click.**

Files are processed on your Mac. Requires Apple Silicon and macOS 26 or later.

</div>

---

Select files or folders in Finder, right-click, and choose an action from **MacEase**. You can convert or compress files without importing them into another app or uploading them to a service. By default, MacEase keeps the original and saves the result in the same folder.

To undo a conversion or compression, open MacEase in the menu bar, find the operation, and click **Undo**.

<div align="center">
<table>
<tr>
<td align="center" width="40%">
<img src="docs/images/convert-en.png" width="270" alt="Finder’s MacEase menu with JPEG selected under Convert for a PNG image">
</td>
<td align="center" width="60%">
<img src="docs/images/compress-en.png" width="410" alt="A 5 MB target for a 13.4 MB image"><br><br>
<img src="docs/images/activity-done-en.png" width="410" alt="Activity after compression with Compare, Undo, and Show in Finder">
</td>
</tr>
</table>
</div>

## Examples

- **Compress a photo or screen recording.** Choose a preset such as **Discord** or **X** under **Compress**. For a 5 MB attachment limit, choose **Compress ▸ Custom Size…** and enter `5`.
- **Convert PNG images to JPEG.** Select one or more PNG files and choose **Convert ▸ JPEG**. MacEase saves a separate JPEG for each image.
- **Edit a photo or video before sharing it.** To hide a street address in a photo, choose **Edit Photo…**, press `X`, select **Solid**, and draw a rectangle over the address. Masking an HDR photo saves an SDR copy. The saved photo may still contain location metadata. In **Edit Video…**, you can cut unwanted scenes or remove silent pauses.
- **Organize a folder.** Choose **Analyze…** to see what takes up space in a folder. **Remove Duplicates…** compares files byte for byte and keeps at least one copy of each. **Remove Empty Folders…** lets you review the folders before moving them to the Trash. With **Organize…**, you can review the folders Apple Intelligence suggests before moving any files.
- **Change directories in Terminal.** Right-click a folder and choose **MacEase ▸ Copy Path**. In Terminal, type `cd` followed by a space, paste the path, and press Return. MacEase adds shell quotes when needed, including for paths with spaces.
- **Inspect a CSV or ZIP file.** Turn on **Show Finder Preview**. In Finder, choose **View ▸ Show Preview** (⇧⌘P) to reserve room for the panel in supported views. You can sort CSV columns or browse a ZIP without extracting it.
- **Download several videos.** Right-click the destination folder, choose **yt-dlp…**, and paste one public URL per line. Start downloads as results appear or add more links. Video and audio each remember your last format. All three modes start with the original format.

See the [User Guide](docs/guide.md) for supported formats, settings, and which actions you can undo.

<details>
<summary>View folder commands, conversion progress, and settings</summary>

<p>
<img src="docs/images/folder-en.png" width="205" alt="MacEase commands for a folder">
<img src="docs/images/activity-run-en.png" width="420" alt="Activity after converting 41 of 48 images">
</p>

<img src="docs/images/settings-general-en.png" width="640" alt="Save options in General settings"><br>
<img src="docs/images/settings-finder-en.png" width="640" alt="Finder Menu settings for images">

</details>

## Install

Requires an **Apple Silicon Mac** running **macOS 26 or later**.

1. Download `MacEase-<version>.dmg` from the [official download page](https://macease-site.pages.dev/#download) and optionally verify its SHA-256 checksum. Open the DMG and drag **MacEase** to **Applications**.
2. Open **MacEase**. Release builds are self-signed and have not been notarized by Apple. If macOS blocks the first launch, click **Open Anyway** in **System Settings > Privacy & Security**.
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
