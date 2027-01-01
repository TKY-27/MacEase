<div align="center">

<img src="docs/images/app-icon.png" width="112" alt="MacEase app icon">

# MacEase

**English | [日本語](README.ja.md) | [简体中文](README.zh-CN.md)**

**Convert, compress, and edit files with a right-click.**

Files are processed on your Mac. Requires Apple Silicon and macOS 26 or later.

</div>

---

Select files or folders in Finder, right-click, and choose an action from **MacEase**. You can convert or compress files without importing them into another app or uploading them to a service. By default, MacEase keeps the original and saves the result in the same folder.

When you convert, compress or edit images, video or audio, MacEase leaves out embedded details such as location, title and cover art. This applies to **Replace original** too. Keep the original if you need those details.

Opening or switching to Finder brings visible MacEase windows to the current Space. If you left a MacEase window to work in another app, returning to Finder restores keyboard focus to that window. Click Finder directly from MacEase to work in Finder. A right-click leaves Finder in front until you choose an action that opens a window.

The storage bar is on by default. In Finder, choose **View > Show Status Bar** to see available space, total capacity and the combined size of selected files. MacEase needs Accessibility to place the bar and Finder Automation to show selection details. If the selection includes a folder or an unknown size, only the count appears.

Double right-click a file for the MacEase menu or hold the right button for a radial menu. Both gestures are on by default and require Accessibility and Finder Automation. In **Settings > Finder Windows**, turn either gesture off or require Option if another app uses it. Choose **Customize and Try…** to assign directions by file type.

<div align="center">
<table>
<tr>
<td align="center" width="50%">
<strong>Double right-click</strong><br>
<img src="docs/images/finder-double-click.png" width="330" alt="MacEase menu opened by double right-clicking in Finder">
</td>
<td align="center" width="50%">
<strong>Hold the right button</strong><br>
<img src="docs/images/finder-radial.gif" width="330" alt="Holding the right mouse button reveals the radial menu in Finder">
</td>
</tr>
</table>
</div>

If Finder hides the MacEase menu in iCloud Drive, including Desktop and Documents, use either gesture while Finder is active. Use empty space in icon or list view to open actions for the current folder. Empty space on the desktop targets the Desktop folder.

Select files in Finder and choose **Quick Search…** from the MacEase menu bar icon. Search for a format, size or saved workflow. In the release build, you can assign a keyboard shortcut to **MacEase…** under **System Settings > Keyboard > Keyboard Shortcuts > Services**. Set up exports and numbered sorting in **Settings > Workflows**. For a custom image or video size, use **Preview…** to compare the original and the trial result.

To reuse a supported operation from this session, select new files and choose **Repeat on Finder Selection…** from the recent operation in the menu bar. Use **Settings > Advanced > Transfer Settings** to move menu layouts, presets and workflows to another Mac. Folder permissions and history stay on this Mac.

Background jobs leave Finder in focus. To check progress, choose **Show Activity** from the MacEase menu bar icon. Activity opens automatically only for problems or questions. Successful jobs disappear immediately. To undo one, find it in the menu bar and click **Undo**.

Retry a failed download in either window. The download row follows the new attempt and offers **Show in Finder** when it finishes. If an editor save fails, fix the cause and save again in the same window to clear the error in Activity.

<div align="center">
<table>
<tr>
<td align="center" width="40%">
<img src="docs/images/convert-en.png" width="270" alt="Finder’s MacEase menu with JPEG selected under Convert for a PNG image">
</td>
<td align="center" width="60%">
<img src="docs/images/compress-en.png" width="410" alt="A 5 MB target for a 13.4 MB image">
</td>
</tr>
</table>
</div>

## Examples

- **Compress a photo or screen recording.** Choose a preset such as **Discord** or **X** under **Compress**. For a 5 MB attachment limit, choose **Compress ▸ Custom Size…** and enter `5`.
- **Convert PNG images to JPEG.** Select one or more PNG files and choose **Convert ▸ JPEG**. MacEase saves a separate JPEG for each image.
- **Convert Office files offline.** Select PPTX, DOCX and XLSX files together and choose **Convert ▸ PDF** to save a PDF beside each original. Presentations and Word documents also export to PNG, JPEG, SVG, Markdown, HTML and TXT. Excel workbooks export to CSV or TSV by sheet.
- **Edit a photo or video before sharing it.** To hide a street address in a photo, choose **Edit Photo…**, press `X`, select **Solid**, and draw a rectangle over the address. Masking an HDR photo saves an SDR copy. In **Edit Video…**, you can cut unwanted scenes or remove silent pauses.
- **Organize a folder.** Choose **Analyze…** to see what takes up space in a folder. **Remove Duplicates…** compares files byte for byte and keeps at least one copy of each. **Remove Empty Folders…** lets you review the folders before moving them to the Trash. With **Organize…**, you can review the folders Apple Intelligence suggests before moving any files.
- **Change directories in Terminal.** Right-click a folder and choose **MacEase ▸ Copy Path**. In Terminal, type `cd` followed by a space, paste the path, and press Return. MacEase adds shell quotes when needed, including for paths with spaces.
- **Rename files in order.** In Finder, right-click an empty area inside a folder and choose **MacEase ▸ Rename…**. Filter by type or extension, sort the files, then choose **1, 2, 3**, **a, b, c** or **A, B, C**. Check the preview before clicking **Rename**. To rename several folders themselves, select them together and right-click. Use an APFS volume for sequences. They’re unavailable on exFAT and FAT32.
- **Inspect a CSV or ZIP file.** Turn on **Show Finder Preview** to sort CSV columns or browse a ZIP without extracting it. Drag the panel’s outer edge to resize it. If neither side of Finder has room, click the tab to expand it. Choose **Finder Preview** from the MacEase menu bar icon to bring the pane back.
- **Keep the original soundtrack.** Choose **Extract Audio > Extract Original Audio** to copy the audio without re-encoding. For conversions, choose the bitrate in **Settings > Audio**. New settings start at 320 kbps for MP3, 256 kbps for AAC and Vorbis, and 192 kbps for Opus. Existing preferences stay in place.
- **Download several videos.** Right-click the destination folder, choose **yt-dlp…**, and paste public links separated by spaces or new lines. Press Return after each link to keep adding videos. Thumbnails appear as they arrive. If analysis fails or a playlist has no available items, click **Retry** on one row or press **⌘R** in the empty field to retry all failed links. Remove a row with **×** or press Return in the empty field to download checked items. Click a title to change the saved name. Choose **Trim…** to keep up to eight parts of a video. MacEase downloads the full video temporarily and saves the selected parts as one MP4 without subtitles. Video and audio each remember your last format. All three modes start with the original format.
- **Number saved downloads.** Click **Rename Downloaded Files…** to preview **1, 2, 3** in **Download Order** and see how many subtitles will also change. Subtitles follow their video through Rename and Undo. The rows and **Show in Finder** update together.
- **Troubleshoot locally.** Open **Diagnostics & Logs…** from the menu bar. **Report Issue…** previews a draft with predefined fields and optional environment details. MacEase sends nothing. Only opening the GitHub form in your browser shares those fields. Logs and file details stay out.

If MacEase restores files but cannot save the updated undo history, it tells you how many items it restored. See the [User Guide](docs/guide.md) for supported formats, settings, and which actions you can undo.

<details>
<summary>View folder commands, conversion progress, and settings</summary>

<p>
<img src="docs/images/folder-en.png" width="205" alt="MacEase commands for a folder">
<img src="docs/images/activity-run-en.png" width="420" alt="Activity after converting 41 of 48 images">
</p>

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

Smaller bundled tools and lossless compression in the installer save disk space. MacEase reuses rename sorting and verified media details, and reads Matroska headers with fewer allocations.

Requires Xcode 26+ (Xcode 27 for macOS 27 features) and [Homebrew](https://brew.sh). `make bootstrap` installs any missing build tools (XcodeGen, CMake, Meson, Ninja, pkg-config, Rust 1.93+, Go, Python 3.11) and builds the pinned dependencies.

```sh
git clone https://github.com/TKY-27/MacEase.git
cd MacEase
make bootstrap     # install build tools, compile dependencies, generate project
make install-dev   # build, locally sign, and launch MacEase Dev in /Applications
make test-quick    # daily checks without the two real-time download tests
```

Use `make test` for all package checks or `make test-device` for the full build, package and host checks on a Mac.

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
