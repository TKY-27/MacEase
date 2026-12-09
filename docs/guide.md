# MacEase User Guide

MacEase lives inside Finder's right-click menu. Select one or more files or folders, right-click, and pick an action — no separate main window or drag-and-drop workflow required.

## Contents

- [How It Works](#how-it-works)
- [Finder Preview & Storage Bar](#finder-preview--storage-bar)
- [Operations by File Kind](#operations-by-file-kind)
  - [Finder Commands](#finder-commands)
  - [Images](#images)
  - [Videos](#videos)
  - [Photo & Video Editor](#photo--video-editor)
  - [Audio](#audio)
  - [PDFs](#pdfs)
  - [Documents & Text](#documents--text)
  - [Folders & Automatic Organization](#folders--automatic-organization)
  - [Archives & General Utilities](#archives--general-utilities)
  - [Media Downloads](#media-downloads)
- [Activity, Undo & Menu Bar](#activity-undo--menu-bar)
- [Conversion Formats](#conversion-formats)
- [Settings](#settings)
- [Requirements & Permissions](#requirements--permissions)
- [Updating MacEase](#updating-macease)
- [FAQ](#faq)

---

## How It Works

- **Tailored menus per selection**: Choosing files of one kind shows that kind's operations directly; mixed selections group choices by kind and count. Items you use most sit in **MacEase**, and everything else stays tidy under **More**.
- **Preset leaves run immediately**: Picking a format or preset starts the job right away. Items ending in **`…`** open a focused window for input, preview, or confirmation.
- **Originals stay safe by default**: Unless you switch **Settings > General > Save results** to **Replace original**, MacEase writes a new file beside the source (adding ` (2)`, ` (3)` on name collisions) and never overwrites existing files. In **Replace original** mode, MacEase verifies the output first and moves the original to the Trash so you can still **Undo**.
- **Works even without the Finder extension**: In iCloud-managed folders that suppress Finder Sync menus (or whenever the extension is off), Release builds also expose **Finder > Services > MacEase…** (`MacEase Dev` Debug builds omit the Services item so Finder never lists duplicates).

> [!IMPORTANT]
> **Extract with HatchZip** is the one intentional exception to original retention: it extracts supported local archives in place while progressively reclaiming archive disk space, without confirmation or Undo. Keep a backup first if you still need the archive file.

---

## Finder Preview & Storage Bar

### Finder Preview

Turn on **Finder Preview** from the Finder **MacEase** menu, the menu bar icon, or **Settings > Finder Windows**. A lightweight read-only panel follows the front Finder window without ever moving or resizing Finder itself:

- **Smart placement**: Docks flush beside Finder when the screen has room (right side first, or left if only the left fits). When space is tight — including full screen — it overlays Finder's right edge and offers a collapse button to tuck into a small edge tab.
- **Quick actions**: Header controls let you step through multi-file selections (`⌥⌘←` / `⌥⌘→`), open with the default app, or click **Edit in MacEase** on photos and videos. Press `⌘F` to search inside text, code, tables, Markdown, HTML, and PDFs, or `⌘W` to turn the preview off.
- **Rich built-in viewers**:
  - **Code & text**: Line numbers, syntax highlighting for 47 languages, encoding switcher (UTF-8/16/32, Shift_JIS, EUC-JP, GB18030, Big5, EUC-KR, and more), full-row diff tinting, and inline markers + warnings for hidden or bidirectional control characters.
  - **Structured data & web**: **Table** / **Source** toggle for CSV and TSV (sortable columns, up to 50,000 rows × 256 columns); **Formatted** / **Source** for JSON and plists; **Preview** / **Source** for Markdown, SVG, and HTML.
  - **Images, PDFs & fonts**: Fit / 100% zoom, double-click zoom, Live Text, alpha checkerboard, animated playback, and metadata popover for images; TOC, zoom, and password unlock for PDFs; multi-size specimen and face switcher for font files and collections.
  - **Archives & media**: Zero-extraction contents browser for ZIP, TAR, and compressed TAR; inline audio player with artwork and volume; native video player; and on-demand **Convert and Play** for non-native formats (such as MKV, WebM, Ogg, FLAC, WMV, or WMA — up to 10 min video / 30 min audio, 512 MiB input, 5-minute conversion timeout, local non-quarantined files only).

> [!NOTE]
> **Untrusted & downloaded HTML stays offline by default.** HTML opens in **Source**, and its **Preview** blocks scripts, links, forms, and network loads unless you click **Run Scripts with Network Access** for that file version or add its parent to **Trusted Folders**. Files carrying macOS internet quarantine stay restricted even inside a trusted folder.

### Storage Bar

When Finder's status bar is visible (**View > Show Status Bar**), MacEase overlays a clean strip showing the volume name, an accent-colored capacity gauge, free space, and the selected item count (leaving Finder's icon-size slider uncovered in icon view). It never inspects selected files, avoiding unexpected permission prompts. Toggle it in **Settings > Finder Windows**.

---

## Operations by File Kind

### Finder Commands

Available directly in the **MacEase** menu (or promoted to Finder's top-level context menu in **Settings > Finder Menu**):

| Command | What it does |
| --- | --- |
| **Update Available** | Appears at the top of **MacEase** when a newer release is published, opening the Update window |
| **Show / Hide Finder Preview** | Toggles the docked Finder Preview panel on or off |
| **New File** | Creates an untitled Text (`.txt`), Markdown (`.md`), Rich Text (`.rtf`), or Word (`.docx`) file in the target folder (supports Undo) |
| **Copy Path** | Copies POSIX paths (one per line) or shell-quoted paths (**Copy Path for Terminal**) |
| **Open Terminal Here** | Opens Terminal — or iTerm, Ghostty, Warp, WezTerm, kitty, or a custom app — at the selected folder |
| **yt-dlp…** | Placed directly in Finder's context menu by default for folders and folder backgrounds to open Media Download |

### Images

| Operation | Summary |
| --- | --- |
| **Edit Photo…** | Batch or single-photo darkroom editor with adjustments, styles, crop, straighten, redactions, and ink/shape markup |
| **Convert** | PNG, JPEG, HEIC, WebP, AVIF, JPEG XL, GIF, TIFF, BMP, TGA, ICO, ICNS, SVG (traced or embedded PNG), PDF, and **SDR** for HDR photos |
| **Compress** | Platform presets (Discord, X, Instagram, Email, Web), quality levels, or an exact decimal **Custom Size…** target |
| **Resolution** | Scale by percentage, long-edge pixels (down to 360 px without enlarging smaller inputs), or **Custom Size…** |
| **Upscale Photo…** | Offline 2× Core ML (`Swin2SR`) super-resolution for one opaque 8-bit SDR still up to 1 MP (`<name>-2x.png`); see [upscaler.md](upscaler.md) |
| **Rotate** | 90° turns, an editable extra angle, plus horizontal and vertical **Flip** |
| **Background** | Remove subject/person background, blur it, replace with green/blue/custom color, or apply **Color Key** |
| **Add Backdrop** | Place a still image with rounded corners and soft shadow over a Light, Dark, Blue Gray, or Sand backdrop (`<name>_backdrop.png`) |
| **Recognize Text** | On-device OCR — copy to clipboard, save as `.txt`, or view in a window |
| **Make PDF / Make GIF / Join Images** | Combine stills into an ordered PDF, a looping 10/5/1 fps GIF, or a Vertical / Horizontal / Grid composite |
| **Extract Frames** | Export every frame of an animated GIF, APNG, WebP, or HEICS as numbered PNGs in a folder |
| **Make Icon** | Generate macOS `.icns`, Windows `.ico`, or an Xcode iOS `AppIcon.appiconset` |
| **Trim Borders / Remove Metadata** | Crop uniform borders, or strip all metadata, GPS only, or chosen EXIF/XMP/IPTC fields |
| **Rename with Apple Intelligence…** | Suggest and preview content-based names on Macs with Apple Intelligence enabled |

### Videos

| Operation | Summary |
| --- | --- |
| **Edit Video…** | Join clips, trim/split/reorder/duplicate/freeze/reverse segments, cut silent pauses, mix background music, adjust color, and add timed markup |
| **Convert** | MP4, MOV, M4V, MKV, WebM, AVI, FLV; animated GIF (plus **GIF for X (15 MB)**), WebP, or APNG; **SDR** tone-mapping for HDR MP4/MOV/M4V |
| **Compress** | Discord, X, Instagram Reels, LINE, Email, 10–100 MB targets, quality levels, or **Custom Size…** |
| **Resolution / Frame Rate** | 50%, 2160p–360p short-edge presets, **Custom Size…**, or 24/30/60 fps |
| **Playback Speed** | 0.5×–4× presets or **Custom Speed…** with pitch-preserving audio across one or many clips |
| **Extract Audio / Remove Audio** | Lossless stream copy (**Original**) or convert to M4A (AAC/ALAC), MP3, AAC, WAV, AIFF, FLAC, Ogg Vorbis, or Opus; or strip audio tracks |
| **Thumbnail / Extract Frames** | Save the first, middle, or chosen frame, or export numbered stills every 1, 5, or 10 seconds |
| **Subtitles** | On-device Speech transcription to SRT, WebVTT, or TXT, plus on-device translated SRT |
| **Rotate / Background** | 90° turns, custom angle, flips, or person/subject background removal, blur, and solid backdrops |

> [!NOTE]
> **Broad input decoding.** Formats that macOS and MacEase's native demuxers cannot read directly (such as WMV, MPEG, VOB, M2TS, MXF, RealMedia, WMA, DTS, WavPack, or Monkey's Audio) decode into a verified staged intermediate via the bundled FFmpeg first, and **always save as a new file** so your original is untouched.

### Photo & Video Editor

The shared dark-mode workspace follows familiar macOS conventions (Photos and Keynote shortcuts, menu bar commands while open, and standard unsaved-changes protection on close or quit):

- **Tools & shortcuts**: `A` Adjust (Light, Color, Detail), `S` Styles (live thumbnail previews), `C` Crop (or select segment under playhead in video), hold `M` to compare with original, `Z` toggle 100% zoom, `⌘R` / `⌥⌘R` rotate, `⌘E` auto-enhance photo, `⌥⌘I` toggle inspector.
- **Video timeline**: `Space` play/pause, `J` / `K` / `L` shuttle (up to 8×), `I` / `O` set trim points, `⌘B` split, `⌫` ripple delete, `⌥F` insert freeze frame (0.1–30 s), `⇧⌘S` save current frame, **Reverse** (segments up to 60 s), **Remove Silence…**, and **Add Music…** (with automatic 1 s end fade).
- **Markup & Redaction**: Floating palette with Select (`V`), Pen (`P`), Marker (`H`), Pencil (`N`), Eraser (`E`), Ruler (`R`), Redact (`X` — Mosaic, Blur, or Solid), Text (`T`), shapes/arrows, standard color well + 8 recent colors + screen eyedropper, cross-editor copy/paste, and Keynote Arrange shortcuts (`⇧⌘F` / `⇧⌘B`).
- **Privacy-hardened redactions**: Solid redactions overwrite covered source pixels *before* any geometry, scaling, or color filter runs, and saving any edit with a redaction strips free-text metadata, embedded thumbnails, cover art, gain maps, Finder tags/comments, and custom ICC profiles (retaining only a strict allowlist of dates, dimensions, camera/exposure facts, and location). Cover lossy/compressed content with a small margin, and empty the Trash if using **Replace Original**.

### Audio

| Operation | Summary |
| --- | --- |
| **Trim…** | Waveform editor with `m:ss.sss` timecodes, `J`/`K`/`L` shuttle, loop preview, and linear fade-in / fade-out |
| **Enhance Audio…** | Offline CPU inference: **Clean Speech** (GTCRN, 16 kHz mono WAV, up to 10 min) or **Vocals & Instrumental** (Spleeter, two 44.1 kHz stereo WAVs, up to 5 min); see [ai-audio.md](ai-audio.md) |
| **Convert** | MP3 (via isolated LAME), M4A (AAC/ALAC), raw AAC, WAV, AIFF, FLAC, Ogg Vorbis, Opus, CAF (PCM/ALAC) |
| **Compress / Normalize Loudness** | Bitrate presets, **Custom Size…**, or ITU-R BS.1770-4 loudness normalization (−14, −16, −23 LUFS with −1 dBTP true-peak ceiling) |
| **Subtitles** | On-device Speech transcription (SRT, WebVTT, TXT) and translated SRT |

### PDFs

| Operation | Summary |
| --- | --- |
| **Edit Pages…** | Reorder or delete pages with live preview, session Undo/Redo, and annotation/outline verification |
| **Merge… / Split / Extract Pages…** | Combine multiple PDFs in custom order, split into one PDF per page, or extract chosen page ranges |
| **Export as Images / Text** | Render pages to PNG, JPEG, or multipage TIFF; or extract text with automatic Vision OCR fallback for scans |
| **Compress / Rotate** | Shrink image-heavy PDFs (kept only if smaller) or rotate all pages |
| **Add or Remove Password…** | Apply PDFKit 128-bit RC4 password protection or unlock and strip restrictions (use **Encrypt or Decrypt…** for modern `age` encryption) |
| **Watermark… / Page Numbers** | Stamp translucent diagonal text or bottom-center / bottom-right page numbers across pages |
| **Rename with Apple Intelligence…** | Suggest a descriptive filename from the document's content |

### Documents & Text

| Operation | Summary |
| --- | --- |
| **Convert** | Export DOCX (keeping embedded pictures), ODT, RTF, RTFD, HTML, Markdown, plist, CSV, JSON, XML, INI, YAML, TOML, SRT, and WebVTT |
| **Pretty Print / Minify / Sort Keys** | Streaming JSON formatting and disk-backed key sorting (ordinal, case-insensitive, or natural order, with pinned keys) |
| **Encoding / Line Endings** | Convert between UTF-8, UTF-8 with BOM, UTF-16, and Shift_JIS; normalize LF or CRLF |
| **Lines** | Sort, deduplicate, remove empty lines, or trim trailing whitespace while preserving encoding and line endings |
| **Compare** | Save a unified `.diff` between two text files |

### Folders & Automatic Organization

<img src="images/folder-en.png" width="460" alt="Finder context menu on a folder showing MacEase folder actions">

| Operation | Summary |
| --- | --- |
| **Organize…** | Group loose files into content-based subfolders locally with Apple Intelligence, previewing policies before any move; optional background watching waits 2 minutes for writes to settle and supports full batch Undo |
| **Compress** | Archive into ZIP, 7z, TAR, or `tar.gz` (retaining dotted folder names like `project.v1.zip`) |
| **Rename… / AI Rename…** | Prefix/suffix, find/replace, numbering, and date rules with live preview, or Apple Intelligence naming for direct images and PDFs |
| **Analyze…** | Combined disk-usage report across selected folders with CSV, JSON, HTML, TXT, and Markdown export |
| **Folder Tree** | Copy a Unicode tree diagram to the clipboard or save as `.txt` / `.md` |
| **Remove Duplicates…** | Byte-verified duplicate finder (size + SHA-256 + byte comparison, never deleting the last copy) |
| **Remove Empty Folders…** | Scan and confirm moving empty directory trees to the Trash |

### Archives & General Utilities

| Operation | Summary |
| --- | --- |
| **Extract with HatchZip** | In-place durable extraction for local ZIP, 7z, TAR, `tar.gz`/`tgz`, and `.NNN` split volumes (`hatchzip-core` 0.1.10) with Pause/Resume; archives using Japanese Windows (CP932) filenames automatically extract to a new folder and keep the archive |
| **Extract** | Non-destructive RAR extraction into a new folder |
| **Browse Contents…** | Inspect, search, preview, and selectively save files from a ZIP archive without unpacking everything |
| **Share with QR Code…** | Temporary 15-minute private-LAN HTTP server with a 32-byte random token for 1–20 files (unencrypted HTTP — use on trusted Wi-Fi/Ethernet only; stays active while the window is open) |
| **Encrypt or Decrypt…** | Standard `age` v1 scrypt passphrase encryption (`.age`, 12+ character new passwords, verified before commit); see [encryption.md](encryption.md) |
| **Find Related Files…** | Read-only folder search for byte-exact copies and visually similar images (Vision feature distance ≤ 0.5) |
| **Checksum / Base64** | Compute SHA-256, MD5, SHA-1, or SHA-512; stream-encode or decode Base64 files |

### Media Downloads

Right-click a folder or folder background and choose **yt-dlp…**:

- Paste or drop public HTTP(S) URLs, press `Return` (or `⌘R`) to **Analyze**, pick **Video**, **Audio Only**, or **Images**, choose format/resolution/subtitles, and press `Return` again to **Download**.
- **Formats**: **No Re-encoding** (Original Format, or MKV preserving all video/audio/subtitle tracks) and **Converts If Needed** (MP4, WebM, M4A, MP3, WAV, FLAC). Activity asks before MP4 or WebM omits extra audio or subtitle tracks.
- **Images mode**: Uses isolated `gallery-dl` on a reviewed allowlist of single public posts, albums, and galleries (1–512 images, writing a `MacEase Source.json` origin record; profile/feed crawling is refused).
- **Boundaries**: Bundled `yt-dlp`, `gallery-dl`, Python, QuickJS-NG, and `ffmpeg` run offline-configured with no user cookies, login, DRM bypass, live-stream recording, local/LAN fetches, or system proxy traversal. See [media-tools.md](media-tools.md).

---

## Activity, Undo & Menu Bar

<img src="images/compress-en.png" width="400" alt="Custom Size compression panel"><br>
<img src="images/activity-run-en.png" width="400" alt="Activity window running"><br>
<img src="images/activity-done-en.png" width="400" alt="Activity window completed">

- **Non-intrusive progress**: **Activity** appears automatically without stealing Finder focus when a job runs longer than 2 seconds. Closing the window never cancels running work.
- **Clear outcomes**: Completed rows separate clean successes (with expandable notes if format differences occurred), stream-omission confirmation questions, **Compare…** (synchronized side-by-side viewer for compressed/converted still images), and **Retry Failed…**.
- **Decimal targets**: Custom size targets use decimal megabytes (`10 MB` = `10,000,000` bytes).
- **Menu bar extras**: Access active jobs, recent batches with **Undo** and **Show in Finder**, **Finder Preview**, and **Pick Color from Screen** (copies `#RRGGBB` and keeps **Last Color** for RGB/HSL copies during the session). Hide the menu bar icon anytime in **Settings > General** — launching MacEase again opens **Settings**.

<img src="images/menubar-en.png" width="300" alt="MacEase menu bar menu">

---

## Conversion Formats

| Source | Targets |
| --- | --- |
| **PNG, JPEG, HEIC, WebP, AVIF, JPEG XL, GIF, TIFF, BMP, TGA, ICO, ICNS, SVG** | Any other format in this row, or PDF |
| **PSD** / **Camera RAW** | PNG, JPEG, TIFF (from PSD composite) / Any still image format or PDF (always keeps original) |
| **Animated GIF, APNG, animated WebP** | GIF, APNG, animated WebP (all frames & timing preserved) |
| **HDR JPEG, HEIC, AVIF, JPEG XL, PNG** | SDR (`Convert > SDR`) |
| **MP4, MOV, M4V, MKV, WebM, AVI, FLV** | Any other container in this row; GIF, animated WebP, APNG; audio formats via **Extract Audio**; **SDR** (from HDR MP4/MOV/M4V) |
| **MP3, M4A (AAC/ALAC), AAC, WAV, AIFF, FLAC, Ogg Vorbis, Opus, CAF (PCM/ALAC)** | Any format in this row |
| **Fallback video & audio** (WMV, ASF, MPEG, VOB, M2TS, RM, MXF, DV, 3GP, Ogg video; WMA, AC-3, DTS, MP2, WavPack, APE, TTA, AMR, RA, MKA) | Any video or audio format above (always saved as a new file) |
| **Audio or Video → Subtitles** | SRT, WebVTT, plain text, translated SRT |
| **PDF** | PNG/JPEG page images, multipage TIFF, TXT (with OCR fallback) |
| **DOCX, ODT, RTF, RTFD** | PDF (DOCX keeps embedded pictures up to 64 MiB), TXT |
| **HTML** / **Markdown** | Source TXT, rendered TXT, PDF / Source TXT, HTML, PDF |
| **CSV** | TXT, JSON, XML, HTML, Markdown |
| **JSON** | TXT, CSV (flat object arrays), XML, XML/binary plist, YAML, TOML |
| **XML** / **INI, CFG, CONF** / **YAML, TOML** / **plist** | TXT, JSON (+ XML for INI; JSON only for plist) |
| **SRT, WebVTT** / **Other recognized text files** | TXT, or the other subtitle format / UTF-8 `.txt` |
| **Folder** | ZIP, 7z, TAR, `tar.gz` |
| **Archives** | Local ZIP, 7z, TAR, `tar.gz`/`tgz`, `.NNN` splits via HatchZip (consumes archive; CP932 names extract to new folder); RAR to new folder |

> [!NOTE]
> MacEase never silently drops animation frames, multipage TIFF pages, HDR headroom, transparency, or extra media tracks: Replace mode refuses lossy format mismatches up front, and new-file saves warn or ask before omitting unpreservable streams. Detailed codec and size bounds live in [SPEC.md](SPEC.md) section 8.

---

## Settings

Open **Settings** (`⌘,`) from the menu bar icon — changes take effect immediately.

<img src="images/settings-general-en.png" width="600" alt="MacEase General Settings"><br>
<img src="images/settings-finder-en.png" width="600" alt="MacEase Finder Menu Settings">

- **General** — UI language (System, English, Japanese), Open at login, notifications, automatic update checks, **Save as new file** vs **Replace original**, unpreservable-content policy (**Ask** or **Save without it** for new files), Activity auto-show/close rules, menu bar visibility, permanent-deletion opt-in, and Welcome window.
- **Finder Menu** — Drag groups between **MacEase Menu**, **More**, **Hidden**, and **Finder Menu** (for commands); toggle individual presets; and customize resize slots, compression targets, platform presets, extra rotation angle, frame rates, loudness targets, Terminal app, and New File templates via **Options…**.
- **Finder Windows** — Finder Preview and Storage Bar toggles, Accessibility & Automation status, per-type preview switches, code font/wrapping, font sample text, and Trusted Folders.
- **Folder Access** — Monitored standard and custom folders, read-access checks, and quick links to macOS Extension, Files & Folders, and Full Disk Access settings.
- **Images, Video, Audio, Text & PDF, Folders, Text Recognition & AI** — Per-format quality/bitrates, background and SVG defaults, animation settings, duplicate matching & folder exclusion rules, JSON sorting options, Shift_JIS fallback policy, OCR/subtitle languages, and the Apple Intelligence switch.
- **Organization** — Per-folder automatic organization policies, pause/resume controls, recent moves, search, category corrections, and batch Undo.
- **Advanced & About** — Concurrency limit, URL-scheme token rotation, Clear History, Reset All Settings (keeps history and preset overrides), Console/diagnostics helpers, version info, and Third-Party Notices.

---

## Requirements & Permissions

| Item | Requirement |
| --- | --- |
| **Hardware & OS** | Apple Silicon Mac, macOS 26.0 or later |
| **Finder extension** | Enables the direct right-click menu (**Finder > Services > MacEase…** works even with it off) |
| **Accessibility & Automation (Finder)** | Needed *only* if you use Finder Preview or the Storage Bar (requested when you turn Finder Preview on) |
| **Apple Intelligence** | Needed *only* for AI Rename and Organize (Upscale Photo and Enhance Audio use bundled models and do not require it) |
| **Speech & Translation assets** | Needed *only* for on-device subtitle transcription and translation |

VoiceOver is not a supported or verified interaction mode, though native accessibility labels are maintained across controls.

---

## Updating MacEase

MacEase checks GitHub Releases at launch and once a day (disable anytime in **Settings > General**). It never downloads or installs updates behind your back. When a new release is out, click **Update Available** in the Finder menu or menu bar to open the Update window, then either run the verified Terminal installer from the [README](../README.md#install) or replace `MacEase.app` in `/Applications` from the new DMG.

---

## FAQ

<details>
<summary><b>MacEase doesn't appear in Finder's right-click menu</b></summary>

Click **Turn On** in the Welcome window or **Turn On Finder Extension** in the menu bar. If macOS needs manual confirmation, it opens **System Settings > General > Login Items & Extensions**. Note that menu items appear only for matching file selections, some formats start hidden under **Settings > Finder Menu**, and iCloud-managed folders that suppress extensions can still use **Finder > Services > MacEase…**.

</details>

<details>
<summary><b>Where are output files saved, and can I undo?</b></summary>

Outputs are saved right beside their source files (numbered if a name is already taken). Use **Undo** in Activity, the completion notification, or **Recent** in the menu bar to move created files to the Trash or restore replaced originals from the Trash. Permanent deletions (when explicitly enabled and confirmed) and **Extract with HatchZip** cannot be undone.

</details>

<details>
<summary><b>Why does macOS show a warning the first time I open the DMG app?</b></summary>

Releases are signed with a stable self-signed certificate (so your macOS privacy grants survive updates) rather than Apple Developer ID notarization. Click **Open Anyway** once in **System Settings > Privacy & Security**, use the signature-verifying Terminal installer in [README.md](../README.md#install), or build from source.

</details>

<details>
<summary><b>Does MacEase send my files anywhere?</b></summary>

No. File conversions, edits, OCR, upscaling, audio enhancement, and AI organization all run locally on your Mac. Network access happens only when you explicitly download media URLs, check GitHub for app updates (optional), share selected files over your local LAN via QR code, or run an HTML preview after granting it network access.

</details>
