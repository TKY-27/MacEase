# MacEase User Guide

In Finder, select one or more files or folders, right-click the selection, and choose **MacEase**. The menu lists actions for the selected file types.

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

Open or switch to Finder to bring visible MacEase windows to your current Space. If you switch from a MacEase tool to another app and return to Finder, you can resume typing in the same tool. Clicking Finder directly from MacEase or opening a context menu keeps Finder in front. Choosing **yt-dlp…** focuses the link field.

### Right-click gestures

Both gestures default to **Right-Click** and require Accessibility and Finder Automation. In **Settings > Finder Windows > Finder Right-Click Gestures**, choose **⌥ Option + Right-Click** or **Off** for either gesture if another app already uses it. Control-click always opens the usual Finder menu.

- **Double-click** a file with the right button to open its MacEase menu. A matching single click waits up to 0.25 seconds after release by default. Choose Fast (0.2 seconds) or Slow (0.4 seconds) to adjust it.
- **Hold** the right button while the ring fills. The default is 0.4 seconds, with options for 0.3 or 0.6 seconds. Slide to a segment and release to choose it. Release at the center, in a gap or outside to cancel. If a screen edge shifts the wheel, move through its center first.
- **Customize and Try…** lets you drag across a sample menu without running anything. Pin a preset, leave a slot empty, or show the full menu. Each file type and mixed selections have separate layouts. Unavailable actions stay blank. HatchZip requires another menu choice.

Use these shortcuts while Finder is active, even when iCloud Drive hides the extension menu in Desktop or Documents. A gesture on empty space in the front folder’s icon or list view targets that folder. On the desktop, empty space targets the Desktop folder. Clicking a selected file uses the selected group. Clicking another identifiable file targets just that file. A changed selection cancels the pending operation. Check **Diagnostics & Logs…** if the gestures are enabled but do not respond.

### Quick Search and workflows

Select items in Finder and choose **Quick Search…** from the MacEase menu bar icon. Type a format, target size, operation or workflow name. Try `mp4` or `5mb`. Use ↑ and ↓ to change the choice, Return to continue and Escape to cancel. In the release build, use **System Settings > Keyboard > Keyboard Shortcuts > Services** to assign your preferred shortcut to **MacEase…**. This leaves your other keyboard shortcuts alone.

In **Settings > Workflows**, save a named export with a file format, a size limit and a maximum resolution, or choose **Sort by kind and number files**. Media exports keep the originals. For sorting, select one folder or files from one folder. Review proposed moves and numbered names before choosing **Move and Rename**.

To use a recent operation again, select the new files in Finder, open the corresponding **Recent** submenu and choose **Repeat on Finder Selection…**. This is available during the current app session for supported exports, transforms and saved workflows. Confirm the target before continuing.

For a custom image or video compression target, choose **Preview…**. Drag the divider or use the slider to compare the original and the trial. For multiple files, switch between them in the sheet. When you confirm a still image with the same file and settings, MacEase can reuse the quality and scale found during preview. It checks the new output against the byte limit. Video estimates use up to the first three seconds, so later scenes can change the final size.

### Finder menu and results

- **Menu contents.** If you select several file types, MacEase groups actions by type and shows the number of files in each group. Use **Settings > Finder Menu** to choose which commands appear directly under **MacEase** and which appear under **More**.
- **Formats and presets.** Choose **Convert > JPEG** to start converting the selected images immediately. An ellipsis (…) means the command opens a window for settings, a preview, or confirmation.

  <img src="images/convert-en.png" width="273" alt="JPEG selected in the Convert submenu for a PNG image">
- **Saving results.** By default, conversions and edits create a file in the source folder. If the name is taken, MacEase adds ` (2)`, ` (3)`, and so on. If you choose **Settings > General > Save results > Replace original**, MacEase verifies the output before moving the original to the Trash. **Undo** restores it while it remains there.
- **Embedded information.** Converting, compressing or editing local media omits locations, camera details, titles, artists and cover art, even when replacing a file. MacEase keeps display and playback information such as color profiles and orientation. Finder tags and file dates normally carry over. Use **Remove Metadata** to remove only selected image fields. Files skipped because no change was needed can still contain their original tags.
- **If the menu is missing.** In the release build, use **Finder > Services > MacEase…** when the extension is off or an iCloud folder hides extension menus. MacEase Dev omits this service to avoid duplicate entries.

> [!IMPORTANT]
> **Extract with HatchZip** normally reclaims archive space as it extracts files. Archives with CP932 filenames are extracted to a new folder and kept intact. The regular Finder command has no confirmation prompt or Undo. Quick Search asks before proceeding. Make a copy first if you need to keep the archive.

---

## Finder Preview & Storage Bar

### Finder Preview

Choose **MacEase > Show Finder Preview** in Finder, use the MacEase menu bar icon, or turn on the preview in **Settings > Finder Windows**. The read-only panel updates when you change the selection in the front Finder window.

- **Return to Finder.** Choose **Finder Preview** from the MacEase menu bar icon to bring Finder back and expand a hidden or collapsed preview. Choose it again with the preview in front to turn it off. Your open MacEase tools return with Finder. Activity and logs stay in the background.
- **Resize or collapse the preview.** The panel attaches to the right of Finder or uses the left when there is more room. Drag the outer edge to resize it. **Collapse Preview** leaves a small tab. If neither side fits, click the tab to expand over the window. Finder keeps its own size and built-in preview setting.
- **Preview controls**: Header controls let you step through multi-file selections (`⌥⌘←` / `⌥⌘→`), open with the default app, or click **Edit in MacEase** on photos and videos. Press `⌘F` to search inside text, code, tables, Markdown, HTML, and PDFs, or `⌘W` to turn the preview off.
- **File previews**
  - **Code & text**: Line numbers, syntax highlighting for 47 languages, encoding switcher (UTF-8/16/32, Shift_JIS, EUC-JP, GB18030, Big5, EUC-KR, and more), full-row diff tinting, and inline markers + warnings for hidden or bidirectional control characters.
  - **Structured data & web**: **Table** / **Source** toggle for CSV and TSV (sortable columns, up to 50,000 rows × 256 columns); **Formatted** / **Source** for JSON and plists; **Preview** / **Source** for Markdown, SVG, and HTML.
  - **Images, PDFs & fonts**: Fit / 100% zoom, double-click zoom, Live Text, alpha checkerboard, animated playback, and metadata popover for images; TOC, zoom, and password unlock for PDFs; multi-size specimen and face switcher for font files and collections.
  - **Archives & media**: Browse ZIP, TAR, and compressed TAR archives without extracting them; inline audio player with artwork and volume; native video player; and on-demand **Convert and Play** for non-native formats (such as MKV, WebM, Ogg, FLAC, WMV, or WMA — up to 10 min video / 30 min audio, 512 MiB input, 5-minute conversion timeout, local non-quarantined files only).

> [!NOTE]
> **Untrusted & downloaded HTML stays offline by default.** HTML opens in **Source**, and its **Preview** blocks scripts, links, forms, and network loads unless you click **Run Scripts with Network Access** for that file version or add its parent to **Trusted Folders**. Files carrying macOS internet quarantine stay restricted even inside a trusted folder.

### Storage Bar

The storage bar is on by default in **Settings > Finder Windows**. In Finder, choose **View > Show Status Bar**. MacEase needs Accessibility to position the bar and Automation for Finder to read the selection. The bar itself never prompts for either permission.

The gauge shows how much of the volume is in use. The text shows free space, total capacity, the selection count and the combined size of selected files. For example, three 4 MB files show **3 selected · 12 MB**. If a folder, package or file of unknown size is selected, only the count appears. MacEase asks Finder for sizes without opening files or scanning folders. Changes to a selected file can take about five seconds to appear.

Narrow windows show fewer details and favor the selected size over the count. The bar leaves the icon-size slider accessible in icon view.

---

### Folder Backgrounds

Show an image behind the files in folders you choose. No folder has one until you add it.

1. In **Settings > Finder Windows > Folder Backgrounds**, click **Choose Image…**.
2. Close the folders' Finder windows and tabs, then click **Add Folders…** and select one or more folders. MacEase needs Automation for Finder.
3. Wait about 10 seconds while MacEase checks for existing backgrounds, then open a folder in Icon view.

- **Size.** The image keeps its proportions and is cropped from the center. Finder draws it from the top left and never resizes it. **Full screen** leaves no empty area, but a smaller window shows only the upper-left part. **Front Finder window** uses the size of the frontmost Finder window when you choose it, so a larger window shows an empty area.
- **Readability.** **Frosted glass effect** blurs and lightens the image behind file names.
- **Limits.** Images appear in Icon view only, and each folder must be added separately. Finder has no separate background setting for its sidebar, which picks up the image's colors in the active window.
- **Existing backgrounds.** MacEase leaves a folder unchanged when it finds a background or cannot check for one. If you just set a background in Finder, wait a little before adding that folder, because Finder saves it with a delay.
- **Remove.** **Remove** restores Finder's default look for one folder. **Remove Image and Backgrounds** clears them all and deletes MacEase's copy of the image. Your original image and files stay unchanged. To clear the setting Finder still keeps, choose **View > Show View Options** in Finder and set **Background** to **Default**.

Reopen a folder's window to see any change.

## Operations by File Kind

### Finder Commands

Available directly in the **MacEase** menu (or promoted to Finder's top-level context menu in **Settings > Finder Menu**):

| Command | What it does |
| --- | --- |
| **Update Available** | Appears at the top of **MacEase** when a newer release is published, opening the Update window |
| **Show / Hide Finder Preview** | Show or hide the preview of the current selection |
| **New File** | Creates an untitled Text (`.txt`), Markdown (`.md`), Rich Text (`.rtf`), or Word (`.docx`) file in the target folder (supports Undo) |
| **Copy Path** | Copies paths for use with `cd`, `open`, or `cat`. MacEase quotes each path as needed and separates multiple paths with spaces. |
| **Open Terminal Here** | Opens Terminal — or iTerm, Ghostty, Warp, WezTerm, kitty, or a custom app — at the selected folder |
| **yt-dlp…** | Placed directly in Finder's context menu by default for folders and folder backgrounds to open Media Download |

### Images

| Operation | Summary |
| --- | --- |
| **Edit Photo…** | Adjust color and exposure, apply styles, crop, straighten, cover sensitive details, or add drawings and shapes to one or more photos |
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
> **Formats that require FFmpeg.** Formats that macOS and MacEase's native demuxers cannot read directly (such as WMV, MPEG, VOB, M2TS, MXF, RealMedia, WMA, DTS, WavPack, or Monkey's Audio) decode into a verified staged intermediate via the bundled FFmpeg first, and **always save as a new file** so your original is untouched.

### Photo & Video Editor

The photo and video editors share keyboard shortcuts and menu commands. If you close the editor or quit with unsaved changes, MacEase asks whether to save them.

- **Tools & shortcuts**: `A` Adjust (Light, Color, Detail), `S` Styles (live thumbnail previews), `C` Crop (or select segment under playhead in video), hold `M` to compare with original, `Z` toggle 100% zoom, `⌘R` / `⌥⌘R` rotate, `⌘E` auto-enhance photo, `⌥⌘I` toggle inspector.
- **Video timeline**: `Space` play/pause, `J` / `K` / `L` shuttle (up to 8×), `I` / `O` set trim points, `⌘B` split, `⌫` ripple delete, `⌥F` insert freeze frame (0.1–30 s), `⇧⌘S` save current frame, **Reverse** (segments up to 60 s), **Remove Silence…**, and **Add Music…** (with automatic 1 s end fade).
- **Markup & Redaction**: Floating palette with Select (`V`), Pen (`P`), Marker (`H`), Pencil (`N`), Eraser (`E`), Ruler (`R`), Redact (`X` — Mosaic, Blur, or Solid), Text (`T`), shapes/arrows, standard color well + 8 recent colors + screen eyedropper, cross-editor copy/paste, and Keynote Arrange shortcuts (`⇧⌘F` / `⇧⌘B`).
- **Hiding information in a photo or video.** Press `X`, choose **Solid**, and draw a rectangle slightly larger than the text or object. MacEase replaces the covered pixels before cropping, scaling, or filtering. In a video, check the entire time range in which the object appears.
- **What remains in the file.** **Solid**, **Mosaic** and **Blur** also remove embedded previews, HDR gain maps, Finder tags and Finder comments. A masked HDR photo is saved as a separate SDR image with a system color profile. File dates remain. Masks leave audio untouched. **Replace original** moves the unedited file to the Trash.

### Audio

Choose **Extract Audio > Extract Original Audio** on a video to keep the
compressed audio packets. For example, AAC in MP4 normally becomes M4A.
If the timing or format cannot be preserved, MacEase stops. Choose a
specific output format to allow conversion.

In **Settings > Audio**, leave **Extracted audio bitrate** on **Automatic**
to allow compatible streams to pass through. A fixed rate forces encoding
for lossy targets only. New installations use MP3 at 320 kbps (CBR),
AAC and Ogg Vorbis at 256 kbps, and Opus at 192 kbps. MP3 VBR quality
0 is the highest setting. Earlier saved values remain in effect.
Higher rates use more space and cannot restore detail already lost.
Choose WAV or FLAC for further editing. A decoded source without a known
bit depth now uses 24 bits for those exports.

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
| **Convert** | Export PPTX, DOCX, XLSX, ODT, RTF, RTFD, HTML, Markdown, plist, CSV, JSON, XML, INI, YAML, TOML, SRT, and WebVTT |
| **Pretty Print / Minify / Sort Keys** | Streaming JSON formatting and disk-backed key sorting (ordinal, case-insensitive, or natural order, with pinned keys) |
| **Encoding / Line Endings** | Convert between UTF-8, UTF-8 with BOM, UTF-16, and Shift_JIS; normalize LF or CRLF |
| **Lines** | Sort, deduplicate, remove empty lines, or trim trailing whitespace while preserving encoding and line endings |
| **Compare** | Save a unified `.diff` between two text files |

Select Office files in Finder and choose **MacEase > Convert**. The menu
shows the formats all selected documents support. For example, select a
PowerPoint presentation, a Word document and an Excel workbook together
to save a PDF beside each original. The originals stay intact even in
Replace mode.

- **PNG, JPEG and SVG** save one image per slide or page. Slide animations
  do not play in exports. Check fonts and page breaks before sharing.
- **CSV and TSV** save values in a separate file for each worksheet. These
  files lose formulas and formatting. An apostrophe may precede text that
  a spreadsheet app could interpret as a formula.
- MacEase runs SwiftOffice locally. It stops when it detects hidden
  slides, sheets, rows or columns, tracked deletions, or number formats
  that hide values, such as `;;;`. Review a copy and remove private
  material before converting it. Check the exported values before sharing.
  White text on a white background, for example, can appear in a CSV.

### Folders & Automatic Organization

<img src="images/folder-en.png" width="219" alt="MacEase commands for a folder, including Compress, Analyze, and Remove Duplicates">

| Operation | Summary |
| --- | --- |
| **Organize…** | Group loose files into content-based subfolders locally with Apple Intelligence, previewing policies before any move; optional background watching waits 2 minutes for writes to settle and supports full batch Undo |
| **Compress** | Archive into ZIP, 7z, TAR, or `tar.gz` (retaining dotted folder names like `project.v1.zip`) |
| **Rename… / AI Rename…** | Edit names, assign a sequence, or use Apple Intelligence to suggest names for images and PDFs |
| **Analyze…** | Combined disk-usage report across selected folders with CSV, JSON, HTML, TXT, and Markdown export |
| **Folder Tree** | Copy a Unicode tree diagram to the clipboard or save as `.txt` / `.md` |
| **Remove Duplicates…** | Checks file sizes and SHA-256 hashes, then compares matching files byte for byte. Keeps at least one copy of each file |
| **Remove Empty Folders…** | Scan and confirm moving empty directory trees to the Trash |

**Rename a sequence.** Use an APFS volume for sequential batch renaming. MacEase refuses sequences on exFAT and FAT32, even when none of the new names are taken.

Open the folder in Finder, right-click an empty area in the folder and choose **MacEase ▸ Rename…**. You can also right-click the folder itself. The preview lists files directly inside it. Choose **Files & Subfolders** to include immediate subfolders. To rename several folders themselves, select them together before right-clicking. Filter folder contents by type or extension and sort by name, creation date, modification date or size.

Choose **1, 2, 3**, **a, b, c** or **A, B, C**. For example, use the prefix `Clip`, separator `-` and three digits for `Clip-001.mp4`. **Edit Name** keeps the existing stem and offers find/replace, prefix, suffix, numbers and dates. Check the preview and conflict count. **Refresh** rescans the folder. Resolve conflicts before clicking **Rename**.

**Undo** restores dependent names together, including swaps. If a file changed or a name is occupied, MacEase skips that group. If a locked file prevents Undo, unlock it in Finder and try **Undo** again. After an interruption, MacEase retries recovery on launch and before the next file change. You can quit while recovery is pending.

### Archives & General Utilities

| Operation | Summary |
| --- | --- |
| **Extract with HatchZip** | Extracts files in place and reclaims space from local ZIP, 7z, TAR, `tar.gz`/`tgz`, and `.NNN` split volumes (`hatchzip-core` 0.1.10) with Pause/Resume; archives using Japanese Windows (CP932) filenames automatically extract to a new folder and keep the archive |
| **Extract** | Non-destructive RAR extraction into a new folder |
| **Browse Contents…** | Inspect, search, preview, and selectively save files from a ZIP archive without unpacking everything |
| **Share with QR Code…** | Temporary 15-minute private-LAN HTTP server with a 32-byte random token for 1–20 files (unencrypted HTTP — use on trusted Wi-Fi/Ethernet only; stays active while the window is open) |
| **Encrypt or Decrypt…** | Standard `age` v1 scrypt passphrase encryption (`.age`, 12+ character new passwords, verified before commit); see [encryption.md](encryption.md) |
| **Find Related Files…** | Read-only folder search for byte-exact copies and visually similar images (Vision feature distance ≤ 0.5) |
| **Checksum / Base64** | Compute SHA-256, MD5, SHA-1, or SHA-512; stream-encode or decode Base64 files |

### Media Downloads

Right-click a folder or folder background and choose **yt-dlp…**.

- Choose **Video**, **Audio Only** or **Images**. Paste up to 100 public HTTP(S) links separated by spaces or new lines. Pasting multiple links into an empty field or dropping links starts analysis. For a single link, press Return or **Analyze** (⌘R). Duplicates are ignored. Invalid links are listed by position so you can correct them.
- Click a title to edit the saved name. Press Return to keep the edit or Escape to cancel. Clear the field to restore the source title. MacEase supplies the file extension and uses the same base name for subtitle files. In Images mode, the name applies to the gallery folder.
- For a video with a known length, click **Trim…** before downloading. Drag the yellow handles or enter start and end times in seconds or as `h:mm:ss.sss`. To cut out the middle, click **Split**, then set the end of the first section and the start of the next. Keep up to eight sections. **Apply** selects the video. **Reset** followed by **Apply** removes the edit.
- MacEase temporarily downloads the entire video, then re-encodes the selected sections as one MP4 without subtitles. Allow space for both files. Format and subtitle choices still apply to other videos in the same batch.
- Up to two links are analyzed at once. Select the items you want and press **Download**. Playlist entries need an explicit selection. Two transfers can run while up to two earlier downloads are being converted or verified. Thumbnails load for visible rows and appear as soon as each one is ready. A slow thumbnail leaves the others visible.
- The field clears as each link enters the queue. Type another URL to keep adding items, or press Return in the empty field to download the checked rows. Click **×** to remove one pending item. From the empty field press **↓** to reach the list, then use **↑** and **↓** to move, **Space** to check or uncheck, **Delete** to remove and **⌘L** to return to the field.
- When analysis fails or a playlist has no available items, use **Retry** on one numbered row or press **⌘R** with an empty field to retry all failed links. Use **×** or Delete on a focused failure to remove it from the queue. Your successful results, names and trims stay in place.
- **Stop Analysis** returns unfinished links to the field. **Clear Results** and closing the window leave downloads running. Open **Show Activity** from the menu bar to check progress.
- All modes start in **Original Format**. MacEase remembers the last tab, separate video and audio formats, audio quality and subtitle file format as soon as you choose them. Select **Original Format** to switch back. Each new window starts in the folder you clicked, without previous URLs, resolution or subtitle language.
- **Video** prioritizes resolution and frame rate and prefers the original soundtrack when available. Choosing a lower resolution keeps the selected soundtrack language. In **Original Format** and **MKV**, the first audio track plays by default, matching **Audio Only**. For silent clips, choose **Video**. **Audio Only** reports when there is no playable audio.
- The download window has its own quality setting. **Standard** uses VBR quality 0 for MP3, 256 kbps for AAC and 192 kbps for Opus when conversion is necessary. Opus also offers 128 and 256 kbps. A matching audio stream keeps its original bitrate. Selections from a shared playlist reuse the position lookup in that batch. If the playlist changes during a long download, retry the affected row to refresh it.
- **Original Format** and **MKV** avoid re-encoding video and audio. MP4, MOV, WebM, M4A, MP3, Opus, WAV, AIFF and FLAC convert when needed. MOV targets QuickTime playback. MP4 and MOV use HEVC Main10 when HDR video needs conversion. Activity asks before MP4, MOV or WebM drops additional tracks or subtitles. Uncompressed WAV and AIFF files can be much larger than the source. Audio Only shows the saved file size after download.
- After transfers finish, click **Rename Downloaded Files…** on an APFS volume. The preview starts with **1, 2, 3** in **Download Order**. Check the new names and the number of matching subtitles, then click **Rename**. For example, `Trip.mp4` and `Trip.ja.vtt` become `1.mp4` and `1.ja.vtt`. Undo restores them together or skips both if either would be unsafe. The row and **Show in Finder** follow the names in both directions. Gallery folders are excluded.
- **Images mode**: Uses isolated `gallery-dl` on a reviewed allowlist of single public posts, albums, and galleries (1–512 images, writing a `MacEase Source.json` origin record; profile/feed crawling is refused).
- **Network access.** The download tools contact public sites directly. They do not use your browser cookies or system proxy, connect to local network addresses, sign in, bypass DRM, or record live streams. See [media-tools.md](media-tools.md) for details on the bundled tools.

---

## Activity, Undo & Menu Bar

<img src="images/compress-en.png" width="400" alt="Custom Size compression panel"><br>
<img src="images/activity-run-en.png" width="400" alt="Activity showing 36 of 48 images converted">

- **Progress.** Choose **Show Activity** from the MacEase menu bar icon to see running jobs. Activity opens automatically only for failures or questions, without taking focus from Finder. Successes disappear immediately, including those with notes. Skips and cancellations alone also disappear.
- **Results.** Choose **Retry Failed…** for eligible failures. If the selected format cannot preserve all tracks, Activity asks whether to continue. Closing the window clears completed failures, keeps questions pending and leaves jobs running.
- **Retrying.** A download follows retries and decisions from Activity in its original row. Dismissing the question cancels that download. For editor errors, fix the cause and choose **Save** again in the same window.
- **Undo.** If MacEase restores files but cannot save the updated history, it reports the restored count. Check free disk space and access to the history folder. Only failed items remain available for another attempt.
- **Decimal targets**: Custom size targets use decimal megabytes (`10 MB` = `10,000,000` bytes).
- **Menu bar.** Click the MacEase icon to view active jobs or choose **Undo** or **Show in Finder** for a recent result. You can also show or hide **Finder Preview** or use **Pick Color from Screen** to copy `#RRGGBB`. **Last Color** lets you copy RGB or HSL values until you quit. If you hide the icon in **Settings > General**, open MacEase again to return to Settings.

---

### Diagnostics and reporting

Open **Diagnostics & Logs…** from the menu bar or choose **Settings > Advanced > Open Diagnostics & Logs**. Check extension and permission status, bundled tools, watched folders and history. **Local Logs** shows up to 300 redacted entries from the last hour. Filter by category or level, or pause refresh. **Copy Diagnostics** copies a local summary without logs.

Choose **Report Issue…** from the menu bar, Advanced settings or a failure. Review the area, operation and failure category. Environment details are optional. The draft excludes file names, paths, URLs, raw errors and logs. MacEase makes no network requests for the report. **Copy Report** keeps the draft on this Mac. **Open GitHub Issue Page** passes the previewed fields to GitHub through your browser. Add reproduction steps there and submit when ready.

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
| **PPTX, DOCX** | PDF (DOCX keeps embedded pictures up to 64 MiB), PNG, JPEG, SVG, Markdown, HTML, TXT |
| **XLSX** | PDF per workbook, CSV or TSV per worksheet |
| **ODT, RTF, RTFD** | PDF, TXT |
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

Open **Settings** (`⌘,`) from the menu bar icon. Search the sidebar by page, topic or menu action. Language changes require a relaunch.

Use **Advanced > Transfer Settings** to export portable preferences, menu layouts, presets and workflows as JSON. Import replaces those settings after confirmation. Credentials, history, folder access, automation policies, replacement and deletion choices stay local. Review imported gestures if another utility uses the same clicks.

On a new installation or after restoring defaults, enable AI Rename and Organize in **Finder Menu** if needed. Find Base64, checksums and text encoding under **More > Developer**. Less common output formats are grouped under **More** inside the format menu.

<img src="images/settings-finder-en.png" width="600" alt="MacEase Finder Menu Settings">

- **General** — UI language (System, English, Japanese, Simplified Chinese, Korean), Open at login, notifications, automatic update checks, **Save as new file** vs **Replace original**, unpreservable-content policy (**Ask** or **Save without it** for new files), menu bar visibility, permanent-deletion opt-in, and Welcome window.
- **Finder Menu** — Drag groups between **MacEase Menu**, **More**, **Hidden**, and **Finder Menu** (for commands); toggle individual presets; and customize resize slots, compression targets, platform presets, extra rotation angle, frame rates, loudness targets, Terminal app, and New File templates via **Options…**.
- **Finder Windows** — Finder Preview, Storage Bar, Folder Backgrounds, right-click gestures, Accessibility & Automation status, per-type preview switches, code font/wrapping, font sample text, and Trusted Folders.
- **Folder Access** — Monitored standard and custom folders, read-access checks, and quick links to macOS Extension, Files & Folders, and Full Disk Access settings.
- **Images, Video, Audio, Text & PDF, Folders, Text Recognition & AI** — Per-format quality/bitrates, background and SVG defaults, animation settings, duplicate matching & folder exclusion rules, JSON sorting options, Shift_JIS fallback policy, OCR/subtitle languages, and the Apple Intelligence switch.
- **Organization** — Per-folder automatic organization policies, pause/resume controls, recent moves, search, category corrections, and batch Undo.
- **Workflows** — Save image or video exports and rules for sorting and numbering files. Run them from Quick Search.
- **Advanced & About** — Settings import and export, concurrency limit, URL-scheme token rotation, Clear History, Reset All Settings (keeps history, workflows and preset overrides), Console/diagnostics helpers, version info, and Third-Party Notices.

---

## Requirements & Permissions

| Item | Requirement |
| --- | --- |
| **Hardware & OS** | Apple Silicon Mac, macOS 26.0 or later |
| **Finder extension** | Enables the direct right-click menu (**Finder > Services > MacEase…** works even with it off) |
| **Accessibility & Automation (Finder)** | Used by Finder Preview, the Storage Bar and optional right-click gestures. Menu bar search, repeat and Folder Backgrounds use Finder Automation. |
| **Apple Intelligence** | Needed *only* for AI Rename and Organize (Upscale Photo and Enhance Audio use bundled models and do not require it) |
| **Speech & Translation assets** | Needed *only* for on-device subtitle transcription and translation |

VoiceOver is not a supported or verified interaction mode, though native accessibility labels are maintained across controls.

---

## Updating MacEase

The installer requests lossless compression for the signed app. All tools and models remain available. Repeat rename previews reuse the sort order, Matroska reads avoid temporary byte arrays, and downloads reuse verified media details.

MacEase checks GitHub Releases at launch and once a day unless you disable update checks in **Settings > General**. You choose when to download and install a release. Click **Update Available** in Finder or the menu bar, then follow the [installation instructions](../README.md#install) for the DMG or the signed Terminal installer.

---

## FAQ

<details>
<summary><b>MacEase doesn't appear in Finder's right-click menu</b></summary>

Click **Turn On** in the Welcome window or **Turn On Finder Extension** in the menu bar. If macOS needs manual confirmation, it opens **System Settings > General > Login Items & Extensions**. Note that menu items appear only for matching file selections, some formats start hidden under **Settings > Finder Menu**, and iCloud-managed folders that suppress extensions can still use **Finder > Services > MacEase…**.

</details>

<details>
<summary><b>Where are output files saved, and can I undo?</b></summary>

By default, converted files appear beside the originals. Choose **Undo** from **Recent** in the menu bar or from the completion notification to move new files to the Trash or restore replaced originals while they remain there. Permanent deletions and in-place **Extract with HatchZip** operations cannot be undone.

</details>

<details>
<summary><b>Why does macOS show a warning the first time I open the DMG app?</b></summary>

Releases are signed with a stable self-signed certificate (so your macOS privacy grants survive updates) rather than Apple Developer ID notarization. Click **Open Anyway** once in **System Settings > Privacy & Security**, use the signature-verifying Terminal installer in [README.md](../README.md#install), or build from source.

</details>

<details>
<summary><b>Does MacEase send my files anywhere?</b></summary>

Conversion, editing, text recognition, upscaling, audio enhancement, and folder organization run on your Mac. **Share with QR Code…** makes selected files available on your local network. Media downloads, update checks, and interactive HTML previews with network access can contact external sites. macOS may also download models and language assets.

</details>
