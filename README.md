# <img src="docs/images/app-icon.png" width="40" height="40" align="center" alt="App icon"> MacEase

MacEase is an open-source Mac app for converting, compressing, and editing media and documents, and organizing folders directly from the Finder context menu.

[Install](#install) · [Examples](#examples) · [User guide](docs/guide.md) · [Build from source](#build-from-source) · [Documentation](#documentation)

<img src="docs/images/finder-menu.png" width="460" alt="Finder context menu with the MacEase submenu open in Japanese">

Right-click a PNG in Finder and choose **MacEase → Convert → JPEG** to save a JPEG in the same folder. The screenshot above shows the Japanese menu, where **Convert** appears as **変換**; MacEase supports English and Japanese UI.

English · [日本語](README.ja.md) · [简体中文](README.zh-CN.md)

## Install

Requires an Apple Silicon Mac with macOS 26 or later.

1. Download `MacEase-<version>.dmg` from the [official download page](https://macease-site.pages.dev/#download) and optionally verify its SHA-256 checksum. Open the DMG and drag **MacEase** to **Applications**.
2. Open **MacEase**. Release builds are self-signed and not notarized by Apple; if macOS blocks the first launch, click **Open Anyway** in **System Settings → Privacy & Security**.
3. Click **Turn On** in the Welcome window to enable the Finder extension, then right-click any file or folder in Finder to use **MacEase**.

<details>
<summary>Install from Terminal with automatic signature verification</summary>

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

`codesign` verifies the script against the pinned release certificate before Bash runs it. The installer then checks the DMG and app signatures and installs MacEase into `/Applications` without needing **Open Anyway**.

</details>

## Examples

Conversions, compression, and edits run locally on your Mac, and originals are kept in the same folder by default.

Processed images, videos, and audio omit embedded metadata such as location, title, and cover art. Because this also applies when **Replace original** is enabled, keep the original file if you need those details.

| Task | Choose in MacEase |
| --- | --- |
| Compress an image or video to 5 MB | **Compress → Custom Size…**, enter `5`, and check **Preview…**. **Discord** and **X** presets are also available. |
| Convert several images at once | **Convert → JPEG** saves a separate file for each image. |
| Convert Office files to PDF | Select DOCX, PPTX, and XLSX files together and choose **Convert → PDF** to save a PDF beside each file. |
| Export documents and slides | Under **Convert** for DOCX and PPTX, export PNG, JPEG, or SVG per page or slide, or Markdown, HTML, or TXT per document. |
| Export Excel sheets | **Convert → CSV** or **TSV** saves each worksheet as a separate file. |
| Redact an address in a photo | Open **Edit Photo…**, press `X` for **Redact**, select **Solid**, and drag over the address. Redacted HDR photos save as separate SDR images. |
| Cut unwanted video sections | Open **Edit Video…** to remove scenes or silent pauses. |
| Extract audio without re-encoding | **Extract Audio → Extract Original Audio** copies the audio track as is. |

<details>
<summary>Folder cleanup, batch rename, Finder Preview, and audio quality</summary>

- Right-click a folder and choose **Analyze…** to inspect disk usage. **Remove Duplicates…** compares files byte for byte and keeps at least one copy of each match. **Remove Empty Folders…** lets you review targets before moving them to the Trash, and **Organize…** previews destinations suggested by Apple Intelligence before moving files.
- Right-click a folder and choose **MacEase → Copy Path** to copy a shell-quoted path ready to paste after `cd ` in Terminal, even when folder names contain spaces.
- Right-click empty space inside a folder and choose **MacEase → Rename…** to filter by kind or extension, sort items, and preview **1, 2, 3**, **a, b, c**, or **A, B, C** sequences. Select multiple folders and right-click to rename the folders themselves. Sequential numbering requires an APFS volume and is unavailable on exFAT and FAT32.
- Turn on **Show Finder Preview** from the context menu or menu bar to dock a preview panel beside Finder for sorting CSV columns or browsing ZIP archives without extracting them. Drag the outer edge to resize the panel, or click its tab when neither side has room. Reopen it anytime from **Finder Preview** in the menu bar.
- Set conversion bitrates in **Settings → Audio**. Defaults are 320 kbps for MP3, 256 kbps for AAC and Vorbis, and 192 kbps for Opus; existing preferences stay unchanged.

<p>
<img src="docs/images/convert-en.png" width="250" alt="Finder MacEase menu with JPEG selected under Convert">
<img src="docs/images/compress-en.png" width="410" alt="Custom Size compression set to 5 MB for a 13.4 MB image">
</p>

</details>

## Download videos with yt-dlp

1. Right-click the destination folder or empty space inside it and choose **yt-dlp…**.
2. Paste a public URL and press Return to start analysis. You can keep adding links while analyzed items remain in the list, or paste multiple URLs separated by spaces or newlines.
3. Click **×** to remove unwanted rows, then choose the items and output format.
4. Click **Download**, or press Return with the input field empty, to save the selected items.

<details>
<summary>Retries, filenames and numbering, format memory, and trimming</summary>

- Click **Retry** on a failed row, or press ⌘R with an empty input field to re-analyze all failed links at once.
- Click a title to edit its saved filename. After downloading on an APFS volume, click **Rename Downloaded Files…** to preview **Download Order** numbering alongside matching subtitle counts; subtitles and **Show in Finder** follow both Rename and Undo.
- Downloads start in **Original Format**, and video and audio remember their last chosen format separately.
- **Trim…** temporarily downloads the source video and combines up to eight selected ranges into a single MP4 without subtitles.

</details>

## Open MacEase directly

Alongside the standard context menu, two right-button gestures open MacEase directly without stepping through submenus while Finder is active.

| Double right-click | Hold the right button |
| --- | --- |
| Opens the MacEase action menu directly. | Wait for the ring to fill, slide to an item, and release to run it. Release in the center to cancel. |
| <img src="docs/images/finder-double-click.png" width="300" alt="MacEase menu opened directly by double right-clicking in Finder"> | <img src="docs/images/finder-radial.gif" width="300" alt="Radial menu opened by holding the right button in Finder"> |

Both gestures are enabled by default and require Accessibility and Finder Automation permissions. If another app uses right-button gestures, disable either gesture or require Option in **Settings → Finder Windows**. Use **Customize and Try…** to assign six radial directions per file kind.

These gestures also work in iCloud Drive folders such as Desktop and Documents when Finder hides extension submenus. Triggering a gesture on empty space in icon or list view targets the current folder; empty space on the desktop targets the Desktop folder.

## Finder and recent actions

- The storage bar is on by default. Choose **View → Show Status Bar** in Finder to view free space, total capacity, and the combined size of selected files; selections containing folders or unknown sizes show the item count only. Positioning requires Accessibility, and reading selection sizes requires Finder Automation.
- Opening or switching to Finder brings visible MacEase windows to the current Space. Switching away from a MacEase window and returning to Finder restores keyboard focus to that window, whereas clicking Finder directly from MacEase or opening a context menu keeps Finder in front.
- Select files in Finder and choose **Quick Search…** from the MacEase menu bar icon to search formats, target sizes, or saved workflows. Release builds let you bind a shortcut to **MacEase…** in **System Settings → Keyboard → Keyboard Shortcuts → Services**.

<details>
<summary>Progress, undo, workflows, settings transfer, and issue reporting</summary>

- Background jobs leave Finder focused; check progress anytime via **Show Activity** in the menu bar. Activity opens automatically only for errors or prompts, and completed jobs clear from the list. Failed downloads can be retried from either the download window or Activity and offer **Show in Finder** when done. If saving from an editor fails, resolve the cause and save again in the same window to clear the error.
- Choose a recent operation in the menu bar and click **Undo** to revert it. If files are restored but the undo history cannot be updated, MacEase reports the restored count. See the [User Guide](docs/guide.md) for undo conditions.
- Select new files in Finder and choose **Repeat on Finder Selection…** from a recent menu bar entry to rerun eligible operations from the current session.
- Save image or video export presets and rules for sorting by kind and numbering in **Settings → Workflows**. Move menu layouts, presets, and workflows to another Mac via **Settings → Advanced → Transfer Settings**; folder permissions and history remain on the original Mac.
- Choose **Diagnostics & Logs… → Report Issue…** in the menu bar to review a local draft. MacEase sends nothing on its own; only opening the GitHub form in your browser passes the selected fields and optional environment info, without logs, filenames, or paths.

</details>

<details>
<summary>View folder menu, conversion progress, and settings</summary>

<p>
<img src="docs/images/folder-en.png" width="205" alt="MacEase menu for a folder">
<img src="docs/images/activity-run-en.png" width="420" alt="Activity window converting 41 of 48 images">
</p>

<img src="docs/images/settings-finder-en.png" width="640" alt="Finder Menu settings for image actions">

</details>

## Build from Source

Requires Xcode 26 or later and [Homebrew](https://brew.sh); macOS 27 features require Xcode 27. Running `make bootstrap` installs any missing build tools — XcodeGen, CMake, Meson, Ninja, pkg-config, Rust 1.93+, Go, and Python 3.11 — and builds the pinned dependencies.

```sh
git clone https://github.com/TKY-27/MacEase.git
cd MacEase
make bootstrap     # install build tools, compile dependencies, generate project
make install-dev   # build, locally sign, and launch MacEase Dev in /Applications
make test-quick    # daily checks excluding the two real-time download tests
```

Use `make test` for all package tests, or `make test-device` for a full build, package, and host verification run on a Mac.

## Documentation

- [User Guide & Supported Formats](docs/guide.md) — everyday usage, Finder Preview, photo and video editors, supported formats, settings, and FAQ
- [Documentation Index](docs/README.md) — architecture, bundled runtimes, platform measurements, and release checks under `docs/`
- [Product Specification](docs/SPEC.md) — authoritative design and acceptance criteria
- [Architecture Decision Records](docs/adr/README.md) — rationale behind technical and UX decisions
- [Contributing](CONTRIBUTING.md) — command reference, code style, testing policy, and release steps
- [Security Policy](SECURITY.md) — vulnerability reporting, code signing, and runtime boundaries
- [Changelog](CHANGELOG.md) · [Code of Conduct](CODE_OF_CONDUCT.md)

## License

MacEase is [MIT licensed](LICENSE). Bundled libraries, models, and isolated helper executables retain their own licenses; see **Settings → About → Third-Party Notices** and [media tools documentation](docs/media-tools.md).

Menu interactions take inspiration from [Flect](https://github.com/Konayukiw/Flect) and are implemented independently for macOS.
