# Changelog

All notable changes to this project are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Use MacEase in Simplified Chinese or Korean, including the Finder menu,
  permission requests, preset names and settings search. Choose a language
  in **Settings > General** or follow macOS.
- Show an image behind the files in folders you choose, from
  **Settings > Finder Windows > Folder Backgrounds**. The image is cropped
  from the center without stretching and can have a frosted glass effect. It
  appears in Icon view only. MacEase leaves folders that already have a
  background unchanged, and removing one restores Finder's default look.

### Changed

- Reword unclear Japanese labels. The redaction tool is now 一部を隠す, and
  file name prefixes and suffixes say where the text is added.

## [6.0.0] - 2027-01-01

### Added

- Show the combined size of selected files alongside storage capacity at
  the bottom of Finder windows. The bar defaults to on and respects a
  saved off setting. Selections with unknown sizes show only the count.
- Double right-click for the MacEase menu or hold for a radial menu.
  Both default to on. In **Finder Windows**, turn either gesture off,
  require Option, set separate timings and assign six directions per file
  type. Try the wheel without changing a file. Diagnostics reports whether
  monitoring is active.
- Open either menu on the desktop and on folder backgrounds in Finder,
  including iCloud locations where Finder hides extension menus.
- Export PowerPoint and Word files to PDF, PNG, JPEG, SVG, Markdown,
  HTML or plain text. Images are saved one per page or slide.
- Export Excel workbooks to PDF or save a CSV or TSV per sheet.
  MacEase stops when it detects hidden slides, sheets, rows or columns,
  or number formats that hide values.
- Save yt-dlp videos as MOV and audio as Opus or AIFF. See the saved
  file size beside completed audio downloads.
- Find operations and saved workflows in Quick Search through the menu bar
  or the system MacEase service. Repeat supported recent operations on a
  new Finder selection during the same session.
- Save media exports with format, dimensions and size limits. Review a
  list of proposed moves before organizing files by kind and numbering them.
- Compare custom image or video compression before saving. Video estimates
  use a sample of up to three seconds.
- Search Settings and transfer portable settings, presets and workflows.

### Changed

- Reuse verified image quality and scale when reopening a preview or saving.
  Skip remuxes that cannot fit the size limit and avoid repeated scans of
  the same FLV clip or Ogg audio file.
- Refresh large Finder selections on change and check them periodically.
  Show each visible download thumbnail as soon as it arrives.
- Retry one failed link or press ⌘R in an empty field to retry all failed
  links. Load visible thumbnails together and start the next transfer
  while an earlier download is being converted or verified.
- Show the Finder preview while file sizes are still loading. Read video
  comparison frames in order and skip unnecessary intermediate files.
- Preserve compatible soundtracks when the video compression budget allows.
  Use actual encoded sizes to narrow audio compression retries.
- Use higher quality defaults for MP3, AAC, Vorbis and Opus. Existing audio
  settings stay in place. Lossless exports of decoded audio without a
  declared bit depth now use 24 bits.
- Share playlist lookups in one download batch. Reuse packet counts for
  unchanged files and skip redundant video and still-image compression work.
- Save compatible fast-start MP4 and single-stream M4A, MP3, WAV or FLAC
  downloads directly after verification.
- Skip video encoding when preparing a soundtrack for extraction from
  unsupported video formats with known, aligned timing.
- Keep analyzed videos, names and trims while entering more links. Use ×
  or Delete to remove a row. Press Return in the empty field to download
  checked items.
- Choose yt-dlp again for the same folder to return to the link field
  without losing the draft or pending videos.
- Resume typing in the last MacEase window when returning to Finder
  after switching from that window to another app.
- Align preview corners with Finder and stop inspecting files while the
  pane is collapsed. Restore the pane from the menu bar.
- Group developer tools and secondary formats under More. New installations
  start with AI Rename and Organize hidden. Existing choices are preserved.
- Keep update prompts out of gesture menus and in-place extraction off the
  wheel. If the selection changes, cancel the pending action.

### Fixed

- Avoid following TikTok short links twice when analysis identifies the video.
  Explain when a website asks you to wait before retrying (HTTP 429).
- Fix MP4 downloads that fail at the end of a stereo AAC track because of
  malformed audio padding. Keep the original audio and video without re-encoding.
- Keep HEVC video visible in QuickTime when an MP4 download repeats the
  same decoder settings within a keyframe.
- Keep the closest video compression result within the size limit when
  the encoder undershoots or a later attempt overshoots.
- Restore pending links when switching between video and images. Remove
  individual failed links without losing edits to successful rows.
- Respect changes to resolution and frame rate limits when repeating
  custom compression. Show saved values before running the action again.
- Resume selection size checks after dragging a Finder window.
- Keep links to empty playlists available for retry and retry a shared
  playlist lookup once on a transient network failure.
- Re-encode incompatible AAC timing during video compression. Keep a fitting
  audio candidate when a higher bitrate runs out of temporary space.
- Respect direct Finder clicks after focus changes and avoid replaying an
  unmatched right-button press when another tool consumes the release.
- Match the displayed dimensions, rotation angles, frame rates, loudness and
  size limits in search. Keep repeat actions after unrelated settings edits.
- Keep failed links in input order with their original numbers. Show the
  last video frame in compression previews when audio continues past it.
- Cancel gestures when Finder returns an incomplete selection or another
  utility takes over. Keep companion windows visible during Finder startup.
- Always create a new image for saved exports. Validate preset names,
  duplicate formats and numeric limits before saving or importing.
- Respect AAC gaps and padding, use the soundtrack length to estimate
  temporary audio space and correct playback timing for sparse AVI files.
- Honor all eight MP3 bitrate choices and prevent macOS from misreading
  the length of some constant-bitrate MP3s after trimming or conversion.
- Preserve eligible AAC-LC packets in raw AAC exports and respect MP4
  trims when encoding is needed.
- Correct surround and subwoofer weighting in loudness normalization
  and include peaks between the last samples of a file.
- Protect animated GIF frame order during parallel compression.
- Keep input windows, including yt-dlp, visible when opening or returning to Finder.
- Remove automatically generated EXIF from PNG exports without metadata.

## [5.2.0] - 2026-12-29

### Added

- Bring open MacEase windows to the active Space when switching to Finder.
  Keep keyboard focus in Finder and respect direct and context clicks.
- Inspect local status and redacted logs in **Diagnostics & Logs**. Preview
  a **Report Issue…** draft without logs or file details. MacEase makes no
  network requests for reports. Only the browser opens the GitHub form.
- Use **Rename Downloaded Files…** to preview **1, 2, 3** in **Download Order**.
  Check the subtitle count before renaming media and subtitles together.
  Undo restores them together. Download rows and **Show in Finder** follow
  renamed files and folders.
- Rename files or selected folders in numeric or alphabetical order. Filter
  and sort the preview, check conflicts and undo dependent changes together.
  Interrupted sequences recover from a journal when MacEase reopens.
- Paste or drop several links at once and edit each download's name before
  saving. Gallery names and subtitle sidecars follow the same choice.
- Choose **Trim…** before downloading a video. Drag the handles or enter
  times to keep up to eight sections. MacEase temporarily downloads the
  full video and joins the selected sections into one MP4 without subtitles.

### Changed

- Leave out embedded details such as GPS, titles and front covers when converting,
  compressing or editing local media. Their omission no longer blocks
  replacement. Keep the original if those details matter to you.
- Skip simulated saves during link analysis and a second page lookup for
  standalone downloads with subtitles.
- Reduce bundled tool size and use lossless compression during installation.
- Keep Finder in focus for background commands. Open Activity automatically
  only for failures or questions. Successful jobs disappear immediately.
  Choose **Show Activity** in the menu bar for live progress.
- Attach Finder Preview to the outside of the window with a collapsible
  Liquid Glass panel. Drag its outer edge to resize it. Finder keeps its own
  preview and window size.

### Fixed

- Keep download progress and results in sync with Activity. Retrying from
  either window starts one transfer. Saving again in the same editor clears
  the previous failure for that file.
- Show the cause of a failed rename first. Keep failed moves available for
  another Undo attempt. If history cannot be saved after a restore, report
  how many items were restored and show the history error separately.
- Use the same video and soundtrack selection during analysis and download.
  Keep the soundtrack language when lowering the resolution and make the
  first audio track the default in multi-track Original Format videos.
  Explain missing audio, keep HDR when converting to MP4 with HEVC Main10,
  and normalize HEVC copies in MP4 to `hvc1` when parameters stay constant.
  Streams with mid-stream parameter changes retain `hev1`.
- Keep the photo inspector open when a delayed dismissal arrives after
  switching back from Markup.

## [5.1.0] - 2026-12-14

### Added

- Analyze two links while two downloads run. Add links mid-batch, start
  downloads as results arrive, or stop analysis and keep unfinished URLs.
- Remember the last download tab, video and audio formats, audio quality
  and subtitle file format. Video, audio and images default to Original Format.
- Dock MacEase in the space Finder reserves with **View > Show Preview**
  (⇧⌘P) in supported views. Otherwise, use the space beside Finder or
  expand a tab at the edge of a crowded window.

### Fixed

- Resolve playlist items on Niconico and other sites, including nested
  playlists. Show fragment progress when the total byte count is unknown.
- Reduce Finder Preview flicker when moving windows and resizing panes.
- Keep the photo inspector open after leaving Markup if it was open before.
- Read RGB gain maps that macOS 26 reports with both ISO and Adobe metadata.
  Save masked HDR photos with an SDR profile even when the source uses Adobe RGB.
- Trim occasional extra silence at the end of HE-AAC audio when extracting
  a track or saving a selected range.
- Keep newly encoded AAC in sync with video in MP4, MOV and M4V files.
- Preserve the first AAC packet and audio timing when copying MKV files
  with one packet of AAC-LC priming to MP4, MOV or M4V.
- Prevent a crash on macOS 26 when an HDR gain map has an invalid EXIF
  orientation.
- Keep standard-definition colors when reversing clips, reserve highlight
  detail in HDR to SDR conversion and allow ProRes intermediates on Macs
  without a hardware ProRes encoder.
- Update bundled audio file checksums after signing, so the installed audio
  tools match the manifest checked by MacEase.

### Changed

- Update yt-dlp to 2026.12.12 and EJS to 0.9.0. Bound subprocess line buffers
  and skip redundant metadata serialization.
- Reuse rendered photo annotations across exposure, style and other adjustments.

- Unified **Copy Path** into a single Finder command that copies shell-quoted
  paths (single-quoted only when needed, space-separated for multiple items) so
  a selected folder pastes directly into `cd <paste>` in Terminal and selected
  files work directly with shell commands such as `open` and `cat`.
- Apple Silicon and hot-path performance optimizations across Finder menus,
  request parsing, text transforms, folder scanning, and media codecs (measured
  on Apple M5, Release build):
  - **Text & syntax highlighting**: 13.7× faster short-line transforms (100,000
    lines: 0.1471 s → 0.0108 s) via zero-allocation byte-level UTF-8 validation
    and a raw-UTF8 fast path; 3.35× faster text batch eligibility checks (1,000
    rejected files: 0.2141 s → 0.0639 s) via single-`stat` POSIX
    `ContentSniffer`; and zero-allocation open-addressed ASCII keyword lookup in
    Finder Preview syntax highlighting.
  - **Finder menu, request parsing & job progress**: 4.25× faster 5,000-path
    request parsing (17.0 ms → 4.0 ms) via zero-allocation UTF-8 `RequestPath`
    validation and single-pass `RunRequest` parsing; 4.0× faster 1,000-item menu
    construction (16.0 ms → 4.0 ms) and 3.8× faster Services entry filtering via
    single-pass UTF-8 `FileKind.classify`; and 2.85× faster large-batch progress
    tracking (204,000 events: 0.1445 s → 0.0508 s) via an O(1) `LaneGate` queue,
    `firstUnfinished` cursor, and per-snapshot timestamp reuse.
  - **Folders & duplicate scanning**: 5.7× faster folder analysis (1,000 files +
    100 empty folders: 0.1650 s → 0.0289 s) via a POSIX
    `opendir`/`readdir`/`fstatat` directory walker and `lstat` identity checks;
    and 1.83–1.85× faster duplicate sampling (50× 4 MB: 7.06 ms → 3.83 ms;
    1,000× 128 B: 24.0 ms → 13.1 ms) via single-descriptor POSIX `pread`.
  - **Image & audio codecs**: 8.1× faster 8-color SVG tracing (512×512: 38.2 ms
    → 4.7 ms) via flat `[Int32]` Marching Squares, parallel layer tracing,
    hoisted Douglas–Peucker simplification, and zero-concatenation curve
    fitting; 5.5× faster pixel opacity checks (20× 3 MP: 23.0 ms → 4.2 ms) via
    `SIMD4<UInt32>` alpha scanning and `vImage`/`memcpy` pixel paths; 2.69×
    faster 256-color PNG quantization with alpha (0.8 MP: 0.5654 s → 0.2105 s)
    via `SIMD4` fast Oklab cube root, zero-allocation Wu splitting, parallel
    Hamerly k-means, flat KD-tree parallel palette mapping, and parallel
    dual-strategy `libdeflate`; 2.10× faster multi-frame GIF encoding (12×
    640×480: 82.2 ms → 39.2 ms) via parallel frame encoding, fused
    diff/mask/bounds, zero-copy multi-frame quantizer sampling, and a packed 16K
    LZW table; 1.55× faster BS.1770-4 loudness metering (60 s 48 kHz stereo:
    26.0 ms → 16.8 ms) via Float `vDSP_conv` true peak and parallel per-channel
    filtering; and 1.50× faster 12 MP HEIC-to-JPEG conversion (117 ms → 78 ms)
    via a shared `CIContext` and `vImage` RGBA-to-RGB conversion.
- Reduced the bundled `media-tools` runtime by 5.66 MiB net (83.5 MB → 77.7 MB;
  `lib-dynload` 14.1 MB → 5.1 MB, `lib/python3.14` 52.7 MB → 41.6 MB) by
  linking Python against shared OpenSSL (`libcrypto.3.dylib` / `libssl.3.dylib`)
  instead of duplicating static `libcrypto` in `_ssl.so` and `_hashlib.so`,
  disabling unused Python C extensions, and pruning unused standard-library
  modules without removing any download or media feature.

### Removed

- **Create Icon** (`image.iconSet` — `.icns` / `.appiconset` / `.ico` icon set
  generator). **Convert > ICO** and **Convert > ICNS** and reading `.ico` /
  `.icns` files remain available, and existing `image.iconSet` records in
  Activity and History still load and support Undo.

### Build

- Added property-based and differential invariant tests
  (`FormatInvariantPropertyTests`, `HotPathInvariantPropertyTests`, and
  `PreviewTokenizerTests` ASCII word-table equivalence checks) covering Oklab
  cube-root accuracy, NEON PNG row filters across widths and bytes-per-pixel,
  Hamerly and exact palette invariants, Float `vDSP` true peak against a Double
  reference across chunk splits, SVG determinism, POSIX shell-injection
  resistance for Copy Path, UTF-8 validation against Foundation, differential
  UTF-8 vs UTF-16LE line transforms, `LaneGate` concurrency and cancellation
  safety, and `RequestPath` idempotency.

## [5.0.0] - 2026-12-08

### Added

- Join still images vertically, horizontally or in a grid from Finder’s More submenu. Gain-map photos use their SDR base. Opaque HEIF photos can join as JPEG. PNG preserves grid padding and transparency and supports canvases beyond the JPEG edge limit. HDR and multiframe refusals name the affected file.
- **Pick Color from Screen** in the menu bar copies the colour under the
  magnifier as HEX. Until you quit, **Last Color** copies it as RGB or HSL too.
- Draw on photos and videos with a pen, marker or pencil from the Markup
  palette. Each ink keeps its colour, thickness and opacity, and the saved
  file matches the preview. The eraser removes whole drawings and never
  touches redactions, and a ruler you can move and rotate keeps lines straight.
- **Add Backdrop** for images saves a PNG copy with padding, rounded corners
  and a soft shadow on a light, dark, blue gray or sand backdrop, ready to
  post. The original is never changed.

- PDF password addition and removal in the Finder menu’s More submenu.
- PDF text watermarks and bottom-center or bottom-right page numbers in More.

- Extract video frames every 1, 5, or 10 seconds from the Finder menu.
- Extract every frame of an animated image as a numbered PNG in a new folder.
- Make a looping GIF from selected still images at 10, 5, or 1 fps.
- Compare two text files and save a unified diff from the Finder menu.

- Lines operations for text files: sort, remove duplicates, remove empty lines,
  and trim trailing whitespace while preserving encoding, byte order marks,
  line endings and the final newline.
- Base64 encode and decode operations for regular files, with streamed input
  and derived outputs that never replace decode sources.

### Changed

- Japanese now uses macOS's own terms throughout: オーディオ for audio, 墨消し
  for redaction and カラー for colour controls.
- The photo and video editor no longer loses edits silently. Its close button
  shows a dot while edits are unsaved, and closing, Cancel or Command-W asks
  Save, Don't Save or Cancel; the window closes after Save only once the save
  succeeds. Quitting with unsaved edits shows one alert with Review Changes…,
  Cancel and Discard Changes. A save in progress can be cancelled from its
  progress and is never discarded by closing or quitting. Joined videos and
  prefilled ranges are asked about too. Escape backs out of the current text
  edit, drag, selection, ruler or tool and never closes the window.
- The editor's inspector can be hidden with the toolbar's Inspector button or
  Option-Command-I and resized by dragging its edge. Entering and leaving photo
  Markup slides it away instead of snapping the image, and Compare with
  Original has its own symbol.
- While an editor is open, MacEase shows a menu bar with Edit, View and Image
  menus that list the main editor commands and shortcuts, including video
  Split, Freeze Frame and Save Frame and a Markup Tools submenu, and Edit ▸
  Undo works.
  Shortcuts follow Photos: hold M to compare, A, S and C for Adjust, Styles
  and Crop, Z for 100%, Command-R and Option-Command-R to rotate, Command-E to
  auto-enhance and the arrow keys between photos. Rotate Left joins Rotate
  Right.
- The Markup palette's colour control is the standard colour well, with the
  last eight colours you used and an eyedropper beside it. Pick Color from
  Screen now confirms what it copied, and in which format, with a
  notification.
- Finder Preview shows the selected file's name with buttons to open it in
  its default app or, for photos and videos, edit it in MacEase. When the
  panel has to lie over Finder, it can collapse to a small tab on Finder's
  edge and expand again.
- Styles show each preset as a small preview of your photo or the first frame
  of the selected video segment, redactions included, instead of a list of
  names.
- Markup items can be cut, copied, pasted (also into another open editor),
  duplicated with Command-D or Option-drag, selected together with Shift-click
  or Select All, and layered from the new Arrange menu with Keynote's keys.
  Shift makes a dragged-out redaction square, keeps proportions while resizing
  and snaps line and arrow ends to 45°. Each is one Undo step. Redactions
  change only while the Select or Redact tool is active, so Select All then
  Delete with a drawing tool keeps them.
- Markup arrow keys move a selected item by one image pixel (ten with Shift),
  and holding an arrow key is one Undo step. Palette tools respond to hover
  and press, and the selected tool shows a chevron when another click opens
  its options. Crop handles show resize pointers and the thirds grid only
  while dragging. The drawing-limit and HDR notices appear under the image as
  information instead of red labels over it.

- Clarify that repeated lossless photo saves can differ slightly as the Metal shader cache warms, including when saving one photo at a time.
- Photo and video **Markup** tools move into a floating palette under the
  image, with any colour from the system colour well, five sizes, ellipses,
  plain lines and text edited in place. Photo Markup gives the image the full
  window width, and an edit holds up to 500 markup items.
- Markup is blended over photos and videos in sRGB, as it looks while you
  draw. The soft edges of existing boxes, arrows and text become slightly
  darker; solid areas and mosaic, blur and solid redactions look the same.
- Update the Japanese Finder and window title for **Upscale Photo…**.

- Release packaging produces a version-specific Terminal installer and detached
  signature. The installer verifies the disk image and app before copying to Applications.
  An existing MacEase release is replaced only if its signature, certificate and
  bundle identifier pass verification. The install guide also shows how to process selected
  files through Finder Services with the extension off.
- Faster media analysis and downloads with yt-dlp 2026.11.23. Ordinary downloads
  resolve the selected page once, and segmented streams fetch up to four fragments at a time.
- TOML import accepts TOML 1.1 syntax, including multiline inline tables and
  times with omitted seconds.
- Finder Preview never moves or resizes Finder windows. It sits beside the
  Finder window when the screen has room and otherwise lies over the window's
  right edge. Drag its outer edge to change its width. The preview and storage
  bar follow Finder at display refresh during motion.
- Skip unused modification-date reads during duplicate scans.
- Reuse encoding detection in Finder text previews.
- Use less memory to compute line numbers in large Finder text previews.
- Detect CSV delimiters faster in Finder previews with large quoted fields.
- Validate long WebVTT headers in linear time.
- Use less memory when reading tags and stream information from heavily padded FLAC files.
- Group large sets of byte-identical files faster.
- **Turn On** in the Welcome window and **Turn On Finder Extension** in the
  menu bar switch the Finder extension on without opening System Settings.
  System Settings opens only if macOS doesn’t confirm the change.
- The Welcome window now lists only the Finder extension, notifications and
  **Open at login**. Folder access and Full Disk Access are in
  **Settings > Folder Access**.

### Removed

- JAR decompilation and the bundled CFR decompiler.

- Finishing recipes and their settings page. Existing output folders and Undo records are retained.

- The standalone **Trace to SVG…** comparison. **Convert > SVG** still offers traced paths and embedded PNG output.

- Finder commands **Cut** and **Move Here**. Existing move history can still be undone.

### Fixed

- Converting a Word document (DOCX) to PDF keeps its embedded pictures at
  their Word size and in reading order, including floating pictures, pictures
  in tables and grouped pictures, with their cropping, rotation and flips.
  DOCX files of up to 64 MiB, such as documents with original phone photos,
  can be converted. EMF and WMF drawings, linked or missing pictures and
  pictures beyond the size or page limits are left out and counted in the
  result; a problem with pictures never stops the text from converting.
- Media downloads report whether a site requires sign-in, protects the media, removed it, restricts it by region, or refused a request. The panel and Activity show the same reason.
- Stalled analysis, transfers and conversions release their slot after 60 seconds of inactivity while the Mac is awake. Local packet scans can finish on slow disks. Transfer output, staged writes and announced waits keep healthy downloads running.
- Before MP4 or WebM drops extra audio, alternate video or embedded subtitles, Activity lists the affected downloads. Closing Activity keeps the files available for a decision. Declining saves nothing for those items.
- Audio Only’s Original Format copies the first audio track without re-encoding. Opus saves as Ogg Opus (.opus), and AAC or ALAC in an MP4-family container uses .m4a. Other single audio files keep their container and extension. Explicit audio formats now use the same first track for codec and bitrate selection.
- Analysis refuses time-range clips and accepts full episodes with a zero start and no end. Large playlists use compact metadata and share the 512-entry limit across nested lists.
- Images no longer enumerates Picarto channels, MyPortfolio indexes or WallpaperCave listing pages. Individual supported projects and wallpapers remain available.
- Downloads check the staged source during conversion and verify the finished file before saving. Damaged conversions and files changed after verification are refused. Other saves can finish while a large download is being verified.

- Positive Tint made photos and videos greener and negative Tint more
  magenta. Positive Tint now adds magenta and negative adds green, as in
  Photos, so edits that use Tint look the other way round from before.
- Positive Warmth and the Warm style made photos and videos bluer, and the
  Cool style made them yellower. Warmth now warms, Warm is warm and Cool is
  cool, so edits that use them look the other way round from before.
- Saving a report or an archive member under a name that is already taken
  now asks for another name in the save dialog instead of offering to
  replace a file MacEase would keep anyway.
- Audio, fallback media and ZIP previews release their temporary files when the preview ends, including overlapping playback requests.

- AVI duration falls back to its main header when an OpenDML frame count is truncated.

- Folder Access keeps saved folders independently removable when their stored identifiers collide.

- Organize Files preserves category and instruction edits made while a new folder is saved or its suggestions are generated.

- Masked exports discard impossible calendar dates and photo coordinates outside the correct axis range.

- Join Images stops if a measured input is replaced before it is drawn.

- Masking a large photo now reports the memory limit before allocating its working buffers.

- Media Download shows the tool failure when every playlist entry is unavailable.

- Redactions no longer let hidden pixels influence edges after rotation or straightening.

- Pixels under a solid redaction no longer reach saved photos and videos
  through an overlapping mosaic or blur, auto-enhance or a joined clip of
  another size; the video preview redacts like the export, and a redaction no
  longer alters the rest of a 16-bit or floating-point photo.

- Mosaic blocks are true averages of the pixels they cover.

- Photos and videos saved with a redaction keep only dates and time zones,
  pixel size and resolution, colour space, camera and lens, exposure settings
  and location from the original. Captions, titles, comments, unknown or
  binary metadata, paths, maker notes, XMP thumbnails, cover art, a Live Photo
  pairing, Finder tags and the Finder comment are left out, and Replace no
  longer carries the original's extended attributes but keeps its permissions. A notice says when
  descriptive metadata, previews, cover art or other embedded data were left
  out. HDR photos are tone-mapped from the masked pixels, so covered pixels no
  longer change the rest of the SDR file. A custom colour profile is replaced
  by sRGB, Display P3 or Adobe RGB, videos keep only a three-letter track
  language and each camera field once, and camera and lens names must look
  like names, so a saved file inherits at most a few hundred bytes of text.

- Undo after a same-name Replace restores the original's group, permissions
  and every access control entry, including inherited ones.

- PCM trims preserve exact sample boundaries when copying and decoding audio.

- Reverse keeps every frame when a GOP starts between whole nanoseconds.

- Invalid UTF-16 files no longer appear as MP3 audio.

- Many downloads, conversions, audio jobs and archive extractions running at
  once no longer freeze MacEase; cancelling them stops their helper tools
  promptly.
- MP3 export fails with a timeout instead of waiting forever when the encoder
  stops accepting audio.
- A stream download with a missing part always says so, instead of sometimes
  reporting only that the media tool failed.
- Best-quality video compares muxed and separate renditions, so a 1080p file
  with sound is no longer passed over for 360p video plus audio.
- Media analysis keeps clear renditions when others may be DRM-protected,
  skips ineligible playlist entries instead of failing the list, offers only
  subtitle languages that can be saved, and accepts uppercase site addresses.
- Retry and transfer resolve from the link you entered, MKV keeps every track,
  and failed download rows state the download's actual reason.
- Encrypted (AES-128) HLS streams download again. Sources offered only over
  RTMP or similar streaming protocols are refused when analyzed, with a reason.
- Best video ranks by height ahead of site hints, including portrait video.
- A page marked possibly DRM-protected downloads from its clear renditions
  instead of failing after analysis offered it.
- A playlist with an unavailable item keeps its other items, and a shared
  post reached through a short link keeps its position.
- Images accepts Mastodon posts and gallery folders, and region-restricted
  media and failed galleries state their own reason.
- More than 512 selected items disable Download with a reason instead of failing.
- Images accepts direct image links, a source offering fetchable audio beside
  RTMP-only video downloads that audio, SAMPLE-AES HLS is refused with a
  reason instead of failing mid-transfer, and region restrictions keep their
  reason when yt-dlp adds advice after the error.
- Cancelling a download, or one that stalls, stops the media tool and every
  program it started while the tool is still running. Once the tool itself
  has exited, cancelling returns at once without signalling anything, and a
  program it left behind ends on its own when it next writes output.
- Ogg files with damaged bytes between pages can yield audio after the gap.
- Category suggestions for a newly added organization folder go to that folder
  and no longer overwrite the settings of the folder selected meanwhile.
- **Add Videos…** in the video editor accepts every video type MacEase opens,
  including MKV.
- **Find Related Files…** clears earlier results when you choose another
  folder, so results from the old folder no longer appear.
- A Finder menu command acts on the items or the folder background it was
  opened for, even after another kind of menu opened in between.
- The **Download Media…** note in Finder menu settings says it appears for one
  selected folder or the folder background.
- The Advanced concurrency picker keeps a saved value above this Mac's
  processor count instead of showing it blank.

- Reject malformed Base64 padding without creating a decoded file.
- Refuse incomplete media container reads when a source is truncated.
- Reject empty Opus packets in audio files.
- Reject Ogg pages that complete audio packets without a valid granule position.
- Stop folder compression if an input file changes while being archived.
- Finder Preview no longer opens off screen beside a Finder window that spans
  two displays, or extends below the screen beside a Finder window that does.
- Finder Preview reloads a selected file that was saved or replaced at the same
  path, at most once a second for a file that keeps changing, and recovers
  from a read error once the file becomes readable.
- Turning Finder Preview off and on in quick succession no longer leaves the
  current file loading forever.
- Finder Preview no longer stays blank when you switch Finder windows and then
  another app while Finder is still answering the previous read.
- Command-W closes Finder Preview while Caps Lock is on.
- Finder Preview shows aliases and symbolic links with the macOS preview
  instead of their raw bytes or a read error.
- Finder Preview no longer lets you play, convert or browse the previous file
  while the next one is loading.
- One Finder item without a local file URL no longer stops Finder Preview and
  the storage bar from showing the rest of the selection.
- Turning Finder Preview off while its Automation request is waiting no longer
  lets the storage bar ask for Automation consent.

### Build

- Verify the release media source archive against its build-time SHA-256.
- Update libjxl to 0.13.0 and its bundled Brotli to 1.2.1 for memory-safety
  fixes, including CVE-2026-111497.
- Update libarchive to 3.8.11 and Zstandard to 1.6.0. The Zstandard update
  fixes CVE-2026-124851 in streaming decompression.
- Bundle Zstandard 1.6.0 in the HatchZip helper and include the additional
  BSD-2-Clause license text from zstd-sys.
- Update toml++ to 3.5.1 for dotted-key nesting and parser assertion fixes.
- Update libaom to 3.15.3 for an AV1 encoder integer overflow fix and update
  the native dav1d decoder to 1.5.5.

### Security

- Media downloads connect only to public internet addresses, without system
  proxies, never fake a location, and open downloaded media only as
  self-contained files. Images admits only reviewed gallery routes, refusing
  profiles, profile media tabs, searches and feeds before fetching them.
  Thumbnails use the same public-address check on every connection, and
  recorded source links drop expiring signatures, including on links without
  a file extension.
- Update the isolated media runtime to FFmpeg 9.0.3, OpenSSL 3.5.10 and
  dav1d 1.5.5 for upstream security and reliability fixes.

## [4.0.0] - 2026-11-26

### Added

- Finder Preview stays on as a setting: turn it on from the Finder menu, the
  menu bar or **Settings > Finder Windows**, and it docks beside the front
  Finder window whenever one is visible and comes back after Finder or MacEase
  relaunches. Closing a Finder window no longer turns it off.

- Finder Preview viewers for SVG, fonts (TTF, OTF, TTC, OTC, WOFF, WOFF2) and
  more text and media types. Images gain Live Text, Fit and 100% with a zoom
  readout, double-click zoom, full-resolution zoom for large photos, a
  transparency checkerboard and an Info popover; animated images respect their
  loop counts and Reduce Motion. Audio shows its artwork, title and artist with
  a volume control. PDFs gain a page field, table of contents, Fit Width,
  Actual Size and an inline password field.

- Find (Command-F) in Finder Preview's text, code, Markdown, HTML and PDF
  views. Rendered Markdown and HTML can be selected and copied, and links within
  a page scroll to their target.

- **Convert and Play** in Finder Preview for video and audio that macOS cannot
  play directly, such as MKV, WebM, Ogg and FLAC, up to 10 minutes of video,
  30 minutes of audio and 512 MiB of input.

- Finder Preview text encodings UTF-32, GB18030, Big5 and EUC-KR; the encoding
  menu shows the detected encoding.

- **Settings > Finder Windows** with the Finder Preview switch, Accessibility
  and Automation status, per-type switches, code font, size and wrapping, font
  sample text, and Trusted Folders.

- A storage bar over Finder's status bar (View > Show Status Bar) shows the
  disk's name, capacity in your accent colour, available space and the number of
  selected items, and leaves Finder's icon-size slider uncovered in icon view.
  It never opens selected files. Turn it off in **Settings > Finder Windows**.

- Finder commands **New File** (Text, Markdown, Rich Text, Word), **Cut**,
  **Move Here**, **Copy Path** (also quoted for Terminal) and **Open Terminal
  Here**. Moving to another disk copies the items and keeps the originals.

- Arrange the Finder menu yourself in **Settings > Finder Menu**: drag groups
  between MacEase Menu, More, Hidden and, for commands, Finder's own menu, or use
  Move Up, Move Down and Move To. Restore Defaults… resets one menu. Your
  existing menu choices carry over.

- Editor markup for photos and videos: mosaic, blur and solid redaction, boxes,
  arrows and text, with a visible range and an overlay lane for video.

- Editor Save Frame (Shift-Command-S), Freeze Frame (Option-F), Reverse for
  segments up to one minute, Remove Silence… and background music with volume
  and a start position in the song.

- Editor 4× speed preset, Up and Down Arrow to jump between segment boundaries,
  an editable playhead clock, photo pinch zoom with Command-plus, Command-minus
  and Command-0, and Apply Adjustments or Style to All Segments.

- When a file holds content MacEase can't carry over, such as timecode,
  subtitles or chapters, MacEase now names it and asks: **Continue Without …**
  in Activity, or a sheet in the editor, Audio Trim, Finishing Recipes and
  Audio Enhancement. Consent applies only to the file version you saw.

- Settings > General: **Check for updates automatically**, **Show in menu bar**
  and **Show recent operations** (all on). While the menu bar icon is hidden,
  open MacEase again to reach Settings.

- The disk image opens a designed install window: drag MacEase onto
  Applications.

- Finder Preview shows CSV and TSV files as a table, with sorting by column,
  Find and Copy of selected rows, up to 50,000 rows and 256 columns. **Source**
  shows the text.

- Finder Preview switches between the faces of a font collection and shows
  each face's style and glyph count.

- Finder Preview highlights 47 languages, opens `Makefile`, `Dockerfile`,
  `Gemfile` and similar files by name, and tints added and removed lines of
  diff and patch files across the whole row.

- Finder Preview marks hidden and direction-changing characters in source
  text, names them on hover, and warns when a file contains bidirectional
  control or tag characters.

- Finder Preview lists the contents of ZIP, TAR and compressed TAR archives
  without extracting them, with search, sorting, Copy Path and a Browse
  Contents button for ZIPs. **Settings > Finder Windows** has an Archives type.

- Video and audio that MacEase could not decode, such as WMV, MPEG, VOB,
  RealMedia, MXF, WMA, DTS, WavPack and Monkey's Audio, can be converted,
  compressed, trimmed and processed through the bundled FFmpeg. The result is
  always a new file, even in Replace mode, and anything that could not be
  carried over is reported. **Convert and Play** in Finder Preview covers these
  formats too.

- The editor timeline works with VoiceOver: the playhead, segments, markup,
  music and silence ranges are described, and segment edits are available as
  VoiceOver actions. This was not tested in a VoiceOver session.

- Press C in the editor to select the segment under the playhead.

- Photo zoom in the editor has a 100% step, counts real pixels, and shows the
  current zoom level.

- **Settings > General > If some content can’t be kept**: choose **Save
  without it** to skip the question for results saved as new files.
  Replacing an original always asks.

- **Options…** for **Open Terminal Here** (Terminal, iTerm, Ghostty, Warp,
  WezTerm, kitty or another app) and **New File** (templates) in
  **Settings > Finder Menu > Commands**.

### Changed

- Finder Preview shows only the content under one top bar, without the title,
  Information rows, folder totals or action bar, and keeps the previous file
  visible while the next one loads. Escape no longer closes it; Command-W and
  the close button still do. Clicking its buttons leaves Finder's keyboard focus
  alone, and no permission prompt appears until you turn the preview on.

- Finder Preview opens HTML in Source. Preview is static, view-only and offline;
  **Run Scripts with Network Access** enables both for that file until it
  changes or MacEase quits. HTML in Trusted Folders opens interactive. Files
  downloaded from the internet stay restricted even in a Trusted Folder: HTML
  renders sealed, Markdown embeds no images and media is not converted.

- Finder Preview Markdown embeds images from the same folder (up to 8 MiB each,
  32 MiB in total). Large HTML previews stream from the file up to 64 MiB.

- Timing-preserving MOV conversions and compressions keep the source's
  timecode track.

- QuickTime reference movies that point to media in other files are refused
  everywhere, with a message asking for a self-contained copy.

- Finder menu values (sizes, compression targets, the extra angle, frame rates
  and loudness targets) moved into **Options…** sheets in Settings > Finder Menu.

- Editor mosaic averages each block, so thin dark text becomes grey blocks
  instead of disappearing.

- Restrict the bundled JavaScript solver to a CLI without file, process, network
  or native-module APIs. Verify denied capabilities during builds and tests.

- Strip debug/local symbols from bundled media and audio helpers before signing,
  retaining dynamic exports and the original offline models.

- Omit unused Python GUI/bootstrap packages, certifi tests and bytecode caches
  from the private download runtime.

- Reduce the bundled JavaScript runtime from Node to source-built QuickJS-NG,
  removing the JIT entitlement. YouTube challenge solving may take a few seconds
  longer; the pinned offline EJS solver and explicit runtime selection remain.

- Enable Hardened Runtime for the app, Finder extension and bundled native
  executables, with measured exceptions confined to interpreter and media/audio
  child processes. Add host Finder Automation entitlement. Distribution remains
  self-signed and unnotarized; the host remains unsandboxed.

- The editor timeline keeps the playhead in view during playback while it was
  visible when playback started; scrolling or zooming the timeline yourself
  stops this.

- Disabled editor controls explain why in their tooltip, and Remove Silence…
  is disabled when nothing audible remains.

- The Settings sidebar groups its pages; Text is now **Text & PDF**, and
  Advanced no longer repeats the Full Disk Access row.

- Plain, consistent wording across the app in English and Japanese, including
  **Open at login**, **Saving Results**, **Show Activity automatically**,
  **Allow permanent deletion**, **Create New Token** and the Welcome headline
  **Set Up MacEase**. Japanese uses one term per concept, such as セグメント,
  再生ヘッド and 取り消す.

- Archive names that are not UTF-8 are read as Japanese Windows (CP932) text
  when Japanese is one of your preferred languages and every such name in the
  archive is valid CP932; otherwise ZIP names are read as CP437 as before.
  Extract with HatchZip sends those CP932 archives through MacEase's own
  extractor, which keeps the archive and supports Undo. Browse Contents uses
  the same rule.

- Browse Contents shows control and text-direction characters in entry names
  as replacement characters and reads ZIP archives with comments up to 65,535
  bytes.

### Removed

- Text editing in Finder Preview (Edit, Save, Revert and the unsaved-changes
  prompts). Existing **Edit Text** history entries remain undoable.

- Finder Preview's media speed, frame step, A–B loop and waveform controls, and
  the PDF thumbnails toggle.

- **Show at Top Level**, **Show All** and **Hide All** in Settings > Finder
  Menu, replaced by the organizer.

### Fixed

- Retrying a failed native dependency rebuild no longer accepts its partial
  outputs as an up-to-date cache.

- Native dependency builds stop when downloading, unpacking, or applying a pinned
  patch fails instead of continuing with incomplete or unpatched sources.

- Automated releases include the matching media-tools source archive and verify
  both artifact checksums before publication.

- Opening a MOV or MP4 whose audio codec macOS cannot decode, such as Vorbis,
  could stop MacEase; it now reports an error or uses the FFmpeg fallback.

- Archive decompression no longer accepts filters that could start an external
  program, including inside another compression layer.

- Extract with HatchZip wrote Japanese Windows file names as unreadable
  characters and could split a name into folders; with Japanese preferred,
  such archives are now extracted with correct names. TAR archives with names
  that are neither UTF-8 nor valid CP932 are refused before anything changes.

- Extracting an archive with MacEase's own extractor could silently keep only
  one of two entries whose names become the same file on the disk (names that
  differ only by case or by Unicode normalisation). Such archives are now
  refused with a message naming both entries, and the archive is kept.

- Compressing or converting a MOV with a timecode track, as most cameras and
  editing apps write, stopped with a refusal; timing-preserving MOV outputs now
  keep the timecode, and other cases ask first.

- The editor preview went silent after a video was cut into segments and played
  across them a few times. Saved files were not affected.

- Downloads, joined-video saves, multi-file Finishing Recipes, automatic
  organization and some Undo steps failed on exFAT and FAT32 volumes, such as
  many USB drives and SD cards.

- Finder Preview tried to play TypeScript files named `.ts` or `.mts` as video;
  they now open as text, while MPEG transport streams with those names still
  play. The preview also keeps your panel width after docking on a smaller
  display and no longer clears itself when Finder answers slowly.

- Finder Preview syntax highlighting no longer treats apostrophes in prose,
  markup text, YAML and C++ digit separators as the start of a string.

### Build

- Fetch ONNX Runtime license documents from a hash-pinned official PyPI
  package, because the upstream repository's license URLs are unavailable; the
  shipped documents are unchanged.

## [3.1.0] - 2026-11-17

### Added

- Edit text/code, Markdown Source, JSON and XML plists in Finder Preview with
  buffer Undo, Find, Save and Revert. Saves preserve encoding/BOM/line endings,
  use loaded-stamp Replace checks and Activity/history Undo, and offer explicit
  UTF-8 confirmation for unrepresentable text. Dirty buffers survive selection
  changes and require Save / Discard / Cancel before closing or quitting.
  Empty buffers remain refused; native editing validation is pending.

- Finder Preview redesign: a light panel flush against the Finder window with
  outer rounded corners, an always-visible close button (Escape and Command-W),
  Show/Hide Finder Preview menu titles, outer-edge resizing, aspect-sized
  previews, Finder-style Information rows and an icon action bar. The window
  shown without Accessibility permission no longer collapses to a sliver.

- Read-only Finder Preview viewers for code/text, HTML, Markdown, JSON/plists,
  images, audio/video and PDFs. Add encoding selection, line numbers, bounded
  highlighting, image zoom, waveforms, A–B loops and PDF thumbnails. HTML scripts
  and networking require per-selection opt-in. Native validation is pending.

- Finder Preview: toggle a host Quick Look panel from Finder, follow the selected
  files, switch among selections, inspect folders, and open photos or videos in
  the existing MacEase editor. Dock to Finder with Accessibility permission and
  follow selections with Automation permission. Native validation is pending.

- Show available updates first inside the Finder MacEase submenu with a blue
  symbol. Finder, menu bar and notification update actions open one native
  window with official downloads, installation instructions and extension settings.

### Changed

- Update the bundled gallery-dl to 1.32.20 and Node to the 26.13.1 security
  release used by yt-dlp.

- Retry only unsaved photos after a partial editor save or cancellation, block
  editing shortcuts while saving, and show each download's result and actions
  as soon as it finishes.

- Keep the yt-dlp window open after Download with per-item progress, Show in Finder
  and Retry, and let Choose… change the destination. Return now downloads listed
  results; Analyze shows its Command-R shortcut. Group formats by whether they
  re-encode, add M4A/MP3 quality choices and explain unshared resolutions.
- Keep the photo/video editor open while saving, closing on success and showing
  the failure reason otherwise. Move Reset All Edits into Undo's dropdown, export
  resolution into its own section and Add Videos… into the timeline bar. Use
  timecode for segment boundaries, one speed control and clearer Copy Edits buttons.

- Present successful Activity results with a success symbol and collapsible notes.
  Completion notifications include note counts instead of note text. Failure
  messages explain the cause and next step, with technical diagnostics available
  in Activity Details. Remove routine original-retention boilerplate.

- Use fixed primary Finder menu groups and a final More submenu, with per-group
  Show at Top Level settings independent of visibility. Include Documents and
  Property Lists in Finder Menu settings. Keep original request indices.
- Open the video editor for over-limit compression and preserve Undo for old
  video trim batches.

- Make the photo/video editor's Save button always create a new file, with
  Replace Original in its dropdown and a Trash/Undo hint. Forced new-file edits
  disable replacement and explain why. Naming and execution share the chosen
  save mode, independently of the global output setting.

- Show a single **MacEase…** Finder Services item; development builds no
  longer add a second **(MacEase Dev)** copy.

### Removed

- Legacy video Trim, Copy as Base64, Inspect Source and Ask Apple Intelligence.
  AI rename, organization, OCR, subtitles and download provenance remain.

### Fixed

- Refuse malformed UTF-16 before editing, and allow source repairs when JSON
  or XML property list formatting fails.
- Keep unsaved edits while Finder is hidden, and prevent edits after the
  quit confirmation while jobs finish cleaning up.
- Use a small thumbnail to determine image dynamic range in Finder Preview.
- Preview SVGs through Quick Look.
- Wait for Finder Automation consent before starting timed selection reads.
- Log every failed operation's cause for diagnosis, not only unexpected errors.
- Hold the last video frame through edited segments when audio outlasts video,
  preserving the remaining audio instead of failing the export.

## [3.0.0] - 2026-11-14

### Added

- Unified Download Media window with Video, Audio Only and Images modes;
  isolated gallery-dl supports direct posts/albums with 1–512 images and a local
  source JSON record. Video/audio downloads record their source URL in WhereFroms.
- Explicit QR sharing of 1–20 files over private-LAN HTTP, with a random token,
  15-minute expiry and invalidation on stop or window close. HTTP is unencrypted.
- Bundled local Swin2SR Core ML 2× upscaling for opaque 8-bit SDR stills up to
  1 MP, always saving a new PNG. No HDR, alpha, animation or multipage input.
- Bundled local CPU audio enhancement: GTCRN speech cleanup to 16 kHz mono WAV
  up to 10 minutes, and Spleeter vocals/instrumental to two 44.1 kHz stereo WAVs
  up to 5 minutes. Originals are retained; tags are not copied.
- Read-only related-file discovery in the chosen folder: exact size/SHA-256/byte
  matches and separately labelled Vision image similarity.
- Standard age scrypt encryption/decryption through an isolated age v1.3.2
  bridge; keep originals, authenticate before publishing plaintext and pass
  session-only passphrases through standard input. New passwords need 12 characters.
- `make toolkit` builds pinned age, audio runtimes/models and the Core ML model;
  bootstrap installs missing Go/Python 3.11. Models ship with the app.

- Original-audio extraction that ignores bitrate settings and refuses implicit conversion.
- Shared yellow video/audio trim ranges, silent skimming, committed playheads,
  zoom gestures and keyboard controls, snapping and session Undo/Redo.
- Progressive audio waveforms and app-hosted trim regression tests.
- Typed `m:ss.sss` trim boundaries and a resizable dark audio trim window.
- Fade in/out for audio trims and video editor segments, previewed and exported alike.
- A waveform lane under video clips in the editor timeline.
- Loop playback and J/K/L shuttle keys in the video editor and audio trim.
- yt-dlp link dropping, a privacy-preserving clipboard link suggestion and result thumbnails.

### Changed

- Closing Activity or dismissing a completed result clears its transient details
  and notification, while jobs, history and Undo remain. Available updates are
  announced daily and stay indicated in the menu bar.
- Update HatchZip core to v0.1.10 with dot-only path, hard-link and extracted-output
  verification fixes, retaining existing formats and no RAR/tar.xz support.
- Distribute unmodified standalone GPL-2.0-only gallery-dl with its own license
  and exact source, alongside model/runtime notices; MacEase source remains MIT.

- Stream all local MP3 output through isolated FFmpeg/libmp3lame, retaining
  CBR/VBR controls and independent decoding and quality tests.
- Align download controls and show actual source video dimensions, excluding storyboards.
- Redesign the photo/video editor like familiar editing apps: dark workspace,
  unified toolbar with centred tools, a transport bar under the viewer,
  a taller filmstrip timeline and an inspector grouped into Light, Color and Detail.
- Simplify the yt-dlp window to one URL field, a checkbox result list,
  Video/Audio Only options and a destination footer.

### Fixed

- Choppy, half-length audio when extracting, converting or editing videos with
  HE-AAC audio, such as TikTok downloads; decoding now uses the real output rate.
- Shortened or misaligned audio after converting MP4 with AAC to MKV by copy;
  MKV now keeps the encoder priming and end padding, like FFmpeg's remux.
- Audio a few milliseconds early or cut short when trimming or converting MKV
  files with an encoder delay, refused copies of AAC MKV audio without block
  durations, and crashes or invalid headers from out-of-range delay or AAC rates.
- Swift exclusive-access crashes while changing video trim boundaries.
- Silent loss of unsupported audio tags during replacement; refuse replacement
  or disclose the loss when retaining the original with New File.
- Incomplete downloads caused by silently skipped media fragments.
- A verified empty H.264 tail found in a TikTok download; preserve every valid
  packet and timestamp, and continue rejecting other corruption.
- Duplicate CSV headers losing fields during JSON/XML conversion, and missing
  UTF-8 BOM in JSON-to-CSV output.

## [2.2.0] - 2026-11-05

### Added

- A top-level Finder yt-dlp action for folder backgrounds and single folders,
  with multiple URLs, explicit playlist selection, output formats, source
  resolutions and optional authored or automatic subtitle sidecars.
- Two concurrent media downloads, cancellation, failure-only retry, numbered
  collision-safe output names, Show in Finder and Undo.
- Bundled isolated download tools with pinned versions, third-party notices,
  corresponding sources and reproducible build instructions.

### Changed

- Show Activity after two seconds of ongoing work without taking Finder focus;
  enable this once on upgrade and preserve later preferences.
- Separate completed-file counts from measured stage progress; show unknown
  totals and compression searches without fabricated percentages.
- Open the localized official download page from update menus and notifications,
  including previously saved update information.


## [2.1.0] - 2026-11-02

### Support

- VoiceOver is outside the supported interaction modes from this release onward.

### Added

- Activity comparisons for original and processed still images, with synchronized
  zoom and position, actual-pixel inspection, dimensions and file sizes.
- Retry failed image, video and audio compression/conversion or PDF compression
  using the original settings, with an editable target size.
- Processing stages, elapsed time and individual file results in Activity.

### Fixed

- Keep Activity hidden by default; open progress and results from the menu bar
  when needed, or enable automatic display in Settings.
- Avoid redundant PNG encoding, repeated palette searches and oversized lossless
  optimization workspaces; propagate cancellation through pixel processing.
- Reuse lossless PNG filter work, remove full-frame RGB copies and release
  palette workspaces promptly.
- Balance PNG target compression with measured resizing and checked 256-color
  candidates. Use full-color resizing when palette reduction loses too much
  fidelity. Keep the full-resolution search when downscaling is disabled and
  reject candidates that fail its quality checks.
- Declare standard sRGB explicitly in balanced palette PNG output while
  preserving custom color profiles.
- Continue palette generation when one color region cannot split further,
  avoiding premature color loss and severe tinting in translucent images.
- Stop unsuccessful PNG target searches without repeating every candidate just
  to calculate a minimum-size estimate; keep the failure explicit and retryable.
- Separate image target-size downscaling settings from video settings while
  preserving existing preferences during migration.
- Keep GIF dithering settings from altering PNG compression output.
- Speed up PNG quality presets without changing their decoded pixels.
- Sign and verify the DMG container before generating its download checksum.
- Keep videos already within a custom byte limit unchanged instead of
  re-encoding them into larger files; reject larger quality-compression outputs.
- Copy compatible video and audio streams independently during conversion,
  while retaining required PCM timing correction for AVI.
- Preserve older recipe execution histories when decoding new image settings.
- Use consistent editor toolbar controls and improve narrow organization and
  recipe layouts; double-click the intended recipe row. Keep editable menu values
  and expanded rename options within their available space.
- Keep Activity reachable after fast jobs finish or its window closes.
- Restore Command-Q from application windows through the normal shutdown path.
- Keep folder-analysis chart labels separate and show an explicit empty state
  when AI Rename has no files.
- Report encoded ICO/ICNS dimensions and accepted GIF palette changes accurately;
  allow static GIF result comparisons.
- Distinguish optional lossless PNG optimization notices from compression
  outcomes and report palette or resolution reductions.

### Safety

- Recheck retry inputs and comparison files against their recorded identities;
  read replacement originals from the recorded Trash location without restoring
  or modifying them.
- Keep comparison and retry information in the current Activity session, with
  the existing persistent history and Finder request formats unchanged.

## [2.0.0] - 2026-11-01

### Added

- Content-based folder organization with editable policy previews, explicit
  per-folder automation, stable-write delays and local Apple Intelligence.
- Recent organization results with old-name search, saved category corrections,
  batch Undo and durable move recovery after interruption.
- Batch photo editing with shared adjustments, independent overrides,
  per-photo automatic correction and bounded preview caching.
- Multi-source video timelines with segment editing, continuous audio and
  letterboxed, source-preserving MP4 export.
- PDF page reordering and deletion with session Undo/Redo and verified
  annotations, form values and internal navigation.
- Saved finishing recipes for mixed images, videos and PDFs, multiple variants,
  folder or ZIP delivery, optional total size limits and one package Undo.

### Safety

- Publish recipe packages only after every required output passes verification;
  keep original inputs and reject changes during processing.
- Journal organization move intent before mutation, avoid overwrites, and remove
  only unchanged, empty folders owned by an undone organization batch.
- Preserve existing history, settings and single-source timeline decoding.
- Disclose SDR/opaque joined-video output before saving; keep all sources.

## [1.4.0] - 2026-10-30

### Added

- Single-source video segments with split, gap-closing deletion, duplication,
  drag reordering, visible controls and a timeline context menu.
- Command-B and Backspace editing with text-field focus protection and session
  Undo/Redo; per-segment speed, volume, color and styles, with global geometry
  and resolution.
- Immediate in-place HatchZip extraction for supported local ZIP, 7z, TAR,
  tar.gz/tgz and recognized numeric split volumes, using a pinned Rust helper
  with hatchzip-core 0.1.8 and UnRAR disabled.
- Durable HatchZip pause/resume and recovery after relaunch, independent of
  ordinary history retention.

### Changed

- Order image and video menus as Edit, Convert, Compress, Resolution.
- Retain the video player surface and prepare frames before presentation;
  coalesce preview work and refine interactive photo previews.
- Remove editor histograms, keyframe-mode controls and slider tick rows.
- Keep ordinary Finder extraction for RAR only; ZIP browsing and selective
  export remain available and retain the archive.
- Require Rust 1.93 or later, including Cargo, when building from source.

### Safety

- HatchZip is an explicit exception to original retention and destructive-action
  confirmation: it starts without confirmation, consumes archive bytes as
  verified output becomes durable, keeps no original archive and has no Undo.
- Verify archives, split volumes, paths, expansion limits and free space before
  destructive extraction; refuse unsupported cloud/network locations,
  hard-linked inputs and untrusted recovery records before mutation.
- Preserve incomplete HatchZip sessions and outputs when paused or when ordinary
  history is cleared; never overwrite existing outputs.

## [1.3.0] - 2026-10-30

### Added

- Shared photo/video editor with a resizable landscape workspace and Liquid Glass Save.
- Direct timeline range handles, range movement, scrubbing, frame stepping and zoom.
- Shared crop, aspect presets, rotation, flips, straightening, color adjustments and styles.
- Photo automatic correction, black point, sharpness, noise reduction, vignette and zoom.
- Video volume/mute, original comparison, session Undo/Redo and luminance/RGB histograms.
- Cancellable temporary playback for supported non-native video formats.

### Safety

- HDR color editing always previews SDR and saves a new SDR file, preserving the original.
- Recheck source identity before saving and exporting; reject animated/multipage photo editing.
- Preserve existing staging, verification, collision handling, Trash and history Undo.

## [1.2.0] - 2026-10-28

### Added

- Image long-edge 720/480/360 px and video 360p presets under Resolution & Size.
- Pitch-preserving video speed presets and arbitrary custom values from 0.5–4×.
- Edit Video combines trimming, speed and resolution, with output previews.
- Folder Access settings and Welcome folder registration using native pickers.
- A Finder Services chooser for locations that suppress Finder Sync menus.

### Fixed

- Register standard and bookmark-resolved user folders explicitly with Finder.
- Preserve video/audio timing across speed changes and silent selections.
- Select supported AAC bitrates for low-sample-rate speed outputs.
- Clarify requested duration when trimming at keyframes.

## [1.1.0] - 2026-10-26

### Added

- Static-PNG SVG tracing with original/output comparison, 1–8 colors, and
  three detail levels. Save keeps the original and writes the displayed paths.
- ZIP browsing with hierarchical search, selected-file previews, and selective
  export with collision-safe names and Undo. Closing releases temporary content;
  startup cleanup recovers content left after a crash.
- Source identity checks for preview exports, bounded ZIP listing and preview
  sizes, and validation of paths, member types, CRCs, and expansion limits.

### Fixed

- Reject special-file inputs before reading job metadata, and preserve persisted
  Undo timestamp compatibility when taking file stamps without opening inputs.

## [1.0.0] - 2026-10-23

### Added

- A Finder context menu for images, video, audio, PDFs, text, folders,
  archives, and JAR files, with English and Japanese localization.
- Image resizing, compression, rotation, flipping, border trimming, format
  conversion, OCR, metadata removal, background editing, and icon export.
- Video resizing, trimming, compression, rotation, frame-rate changes, audio
  removal, container conversion, animation export, thumbnails, and backgrounds.
- Audio conversion, compression, loudness normalization, and trimming.
- Folder renaming, trees, disk usage reports, duplicate and empty-folder removal,
  and ZIP, 7z, TAR, or tar.gz creation.
- Archive extraction with path, link, and size checks; JAR decompilation with
  bundled CFR and a separately installed Java runtime.
- PDF merge, split, page extraction, rotation, compression, and image or text export.
- Text encoding and line-ending changes, structured conversions, and JSON formatting.
- Optional Apple Intelligence naming and reviewed plans for supported operations.
- Editable platform presets, menu bar progress and history, onboarding, settings,
  GitHub update checks, and Undo for supported file operations.
- HDR-to-SDR conversion for supported images and video through Convert > SDR.
- Audio transcription to SRT, WebVTT, plain text, or translated SRT.
- DOCX, ODT, RTF, and RTFD export to PDF or TXT.
- Offline HTML export to PDF or rendered TXT.
- Markdown export to HTML or PDF, with raw HTML and unsafe links omitted.
- JSON conversion to and from YAML, TOML, and XML or binary property lists.
- Plain-text SRT and WebVTT conversion with timing preserved.
- PSD composite export to PNG, JPEG, or TIFF, retaining the layered original.
- Multipage TIFF export from PDF at the saved image resolution.
- M4A ALAC audio extraction, CAF PCM and ALAC conversion, and AIFF-C input.
- TGA conversion on systems where ImageIO supports reading and writing it.
- An Activity window with batch and folder-scan progress, Stop, results, and Undo.
- Individual Finder menu visibility and editable resize, compression, and
  extra-angle values, with validation and reset.
- Duplicate matching filters and policies to keep the oldest or newest copy
  automatically, while retaining byte-by-byte verification.
- Folder, filename, and extension exclusions for all folder scans or individual
  features.
- Combined multi-folder Analyze reports with CSV, JSON, HTML, TXT, and Markdown
  exports.
- OCR file encoding choices and a custom Shift_JIS replacement character.
- JSON sort options for comparison, direction, pinned keys, and primitive arrays.
- Embedded-PNG SVG output and PDF page images saved next to the source.
- SHA-1 and SHA-512 checksum menu choices, hidden by default on new installs.
- Reset All Settings in Advanced, retaining history and edited platform presets.
- A menu bar attention badge after a batch with failures, or when the Finder
  extension is off after setup. Opening the menu clears it.

### Changed

- New app icon, menu bar icon, and Finder menu icon: a page with a context
  menu. The menu bar icon tells VoiceOver whether MacEase is working.
- Conversions and edits save new files by default, with collision-safe names
  and Undo. Replace original remains an option in General settings.
- Finder menus run presets and formats directly, group Flip under Rotate and
  animations under Convert, and offer Custom Size only for Resize and Compress.
- Settings uses a sidebar, with Finder Menu controls and persistent operation
  defaults replacing option panels.
- One Welcome window handles setup. Reopening the app shows Welcome until setup
  is done, then Settings.
- Completion banners avoid duplicating results retained in Activity. Skipped
  files are counted separately from failures.
- Empty-folder removal uses a confirmation alert after scanning in Activity.
- Large text encoding and line-ending conversions use less memory.
- JSON formatting streams input and output; key sorting uses temporary disk
  storage instead of retaining the entire document in memory.
- Case-insensitive JSON key comparison and pin matching fold keys in chunks.
- Large Images to PDF jobs write pages incrementally instead of retaining them all.
- Large removal batches write less undo history while keeping committed removals
  recoverable after an application crash.

### Fixed

- Report successful conversions as complete in Activity and group repeated
  notices without counting them as failures.
- Show Finder actions on separately mounted and network volumes, including
  volumes attached after the extension starts.

- When ImageIO cannot preserve a valid HDR gain map during an image edit,
  new-file output uses SDR with a warning. Replace still refuses HDR loss.
- Keep natural JSON ordering deterministic for long combining-character
  prefixes affected by Foundation's string-representation-dependent results.
- Bound natural JSON key comparison memory with disk-backed collation while
  preserving existing Unicode and numeric ordering.
- Expose settings switch titles and onboarding status labels to VoiceOver.
- Keep Finder catalog versions stable across launches with unchanged metadata
  settings, avoiding rejected requests caused by unordered set encoding.
- Preserve U+FEFF within UTF-8 text at chunk boundaries during encoding,
  line-ending and JSON formatting operations.
- Split SVG luminance calculation into typed components so Xcode 26 can build it.
- Use macOS's system Bash for native dependency builds, avoiding a heredoc
  hang with a PATH-selected Bash installation.
- Regenerate bundled third-party notices before packaging a DMG, so cached native
  builds cannot omit the Swift package and toml++ licenses.
- MKV and WebM files from ffmpeg or mkvmerge no longer report lost metadata
  or refuse replacement because of encoder and statistics tags.
- FLV files written by ffmpeg, OBS and similar tools convert and edit again;
  their technical and encoder metadata no longer blocks processing.
- Refuse INI global keys matching section names before JSON or XML output,
  reporting the offending path instead of merging conflicting values.
- Preserve disabled Matroska/WebM tracks in supported video outputs and
  disclose or refuse enabled-state loss in other destinations.
- Preserve Opus output gain when extracting or re-encoding Matroska and WebM
  audio.
- Preserve 16-bit SDR precision in PNG and TIFF image edits, including
  arbitrary-angle rotation and transparent padding.
- Preserve native video clean aperture and pixel aspect ratio when copying
  MOV, MP4 and M4V inputs to Matroska, with the existing loss warning or
  replacement refusal for unsupported geometry.
- Preserve Matroska display aspect and pixel cropping when supported; warn
  about unsupported output geometry and refuse replacement before staging.
- Stop further file changes when undo history cannot be saved, and resume after
  pending history is successfully synchronized.
- Refuse duplicate JSON row keys in CSV and conflicting XML text or attribute
  names, reporting the offending path.
- Detect Matroska track names and BCP47 languages before metadata loss checks;
  warn for new files and always-derived exports, and refuse replacement.
- Preserve ALAC/FLAC source precision in lossless audio extraction, refusing
  unknown or unrepresentable precision before staging.
- Preserve PCM extraction delays, gaps, and trim edits without reducing
  integer precision.
- Refuse audio replacement when tags cannot be preserved or read; new-file
  conversion reports a warning and retains the original.
- Refuse lossless audio transforms above 24-bit integer or 32-bit float
  source precision before writing instead of silently losing precision
  through Float32 decoding.
- Video compression preserves transparency in supported MOV and WebM outputs.
- Arbitrary-angle video rotation preserves source transparency in alpha outputs.
- Matroska and WebM title or tag loss warns for new files and refuses replacement.
- HDR thumbnails tone-map to SDR and report the conversion while keeping originals.
- Explicit video SDR conversion checks metadata loss before staging and after writing.
- Ordinary video edits preserve supported PQ/HLG HDR with HEVC Main10.
  SDR-only outputs tone-map with a warning; replacement refuses HDR loss.
- Dolby Vision 8.4 (iPhone HDR) new-file edits keep the HLG base layer or
  tone-map for SDR targets, with warnings; replacement refuses.
- Native video remuxes and edits preserve metadata and track attributes;
  unsupported property loss warns for new files and refuses replacement.
- Preserve Finder dates, tags, and comments on source-backed exports.
- Apply the confirmed batch rename preview with snapshotted exclusions and
  targets; refuse names occupied after confirmation.
- Keep single-folder archives inside the archive-stem extraction folder.
- Image conversions disclose lost EXIF, XMP and IPTC metadata in new-file mode
  and refuse replacement before writing when the target cannot preserve it.
- Ordinary multipage TIFF edits preserve each page's own metadata.
- Generated TOML above 1 MiB remains valid within the 8 MiB output limit.
- Pipe-delimited CSV conversion detects columns while preserving quoted fields.
- Automatic duplicate removal saves each Trash move before continuing, preserving
  Undo after interruption and stopping when history cannot be saved.
- Native audio copying preserves source priming, end padding, and presentation
  timing during remuxing, video conversion, trimming, and audio extraction.
- Audio copying into containers without edit lists avoids negative start
  timestamps and preserves A/V timing within one audio frame. Matroska and
  WebM retain Opus delay metadata.
- TIFF metadata stripping preserves each page's retained metadata and checks
  all pages for fields to remove.
- Property-list conversion rejects excessive shared-value expansion before
  generating JSON and includes the final newline in its output limit.
- Convert > SDR only offers supported video containers and rejects unsupported
  inputs before AVFoundation opens them.
- New image outputs warn when flattening transparency or tone-mapping HDR.
  Image edits and format conversions in Replace mode refuse unrequested losses.
- Image conversions reject frame or page loss and preserve representable finite
  animation loop counts.
- Output naming advances past occupied paths, including dangling symbolic links.
- YAML conversion rejects excessive alias expansion, and XML property lists
  reject duplicate dictionary keys before values can be lost.
- Repeated TOML conversions release their native allocations.
- Failed staging cleanup is retried, and normal quit waits briefly for cancelled
  jobs to clean up.
- HDR videos with edit lists, such as those encoded with x265, convert to SDR
  instead of being refused.
- Folder-scan progress no longer moves backward when callbacks arrive out of order.
- The menu bar's busy icon stays still when Reduce Motion is enabled.
