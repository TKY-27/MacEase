# MacEase Specification

This document is the single source of truth for MacEase across versions 1 through 5 (including the milestone additions in sections 20–25). When code and this document disagree, this document wins; when a decision changes, update this document, its `## Changelog`, and add an ADR under [`docs/adr/`](adr/README.md).

## Contents

1. [Overview](#1-overview)
2. [Platform and tooling](#2-platform-and-tooling)
3. [Architecture](#3-architecture) — [Components](#31-components) · [Repository layout](#32-repository-layout) · [Extension & host protocol](#33-extension-and-host-protocol) · [Job engine](#34-job-engine) · [File commit model](#35-file-commit-model) · [History & undo](#36-history-and-undo) · [Native dependencies](#37-native-dependencies) · [Format implementations](#38-format-implementations)
4. [Finder menu](#4-finder-menu) — [Scope & selection](#41-scope-and-selection) · [Structure & pruning](#42-structure-and-pruning) · [Classification](#43-classification) · [Menu groups & defaults](#44-menu-groups-and-defaults) · [Finder commands](#45-finder-commands)
5. [Panels](#5-panels)
6. [Progress and feedback](#6-progress-and-feedback)
7. [Settings](#7-settings)
8. [Operations](#8-operations) — [Images](#81-images) · [Photo & video editor](#811-photo-and-video-editor) · [Editor markup, frame & sound tools](#812-editor-markup-frame-and-sound-tools) · [Videos](#82-videos) · [Audio](#83-audio) · [Folders](#84-folders) · [Archives](#85-archives) · [PDFs](#86-pdfs) · [Text & documents](#87-text) · [All files](#89-all-files) · [Target-size compression](#810-target-size-compression) · [Video background removal](#811-video-background-removal) · [HDR & SDR conversion](#812-hdr-and-sdr-conversion) · [Target conversion matrix](#813-target-conversion-matrix) · [ZIP browsing](#814-zip-browsing)
9. [Presets](#9-presets)
10. [Apple Intelligence](#10-apple-intelligence)
11. [Onboarding and first launch](#11-onboarding-and-first-launch)
12. [Updates](#12-updates)
13. [Error handling](#13-error-handling)
14. [Security and privacy](#14-security-and-privacy)
15. [Localization](#15-localization)
16. [Non-functional requirements](#16-non-functional-requirements)
17. [Testing](#17-testing)
18. [Build, CI, signing and release](#18-build-ci-signing-and-release)
19. [Out of scope for v1](#19-out-of-scope-for-v1)
20. [Version 2.0 (Organization & batch editing)](#20-version-20)
21. [Version 2.1 stabilization (Compression, comparison & retry)](#21-version-21-stabilization)
22. [Version 2.2 media downloads](#22-version-22-media-downloads)
23. [Audio preservation and timeline stabilization](#23-audio-preservation-and-timeline-stabilization)
24. [Version 3.0 (Gallery downloads, QR sharing, AI enhancement & encryption)](#24-version-30)
25. [Version 3.1+ (Finder Preview, storage bar & media decode fallback)](#25-version-31)
- [Changelog](#changelog)

## 1. Overview

MacEase is a macOS toolkit that converts, compresses, resizes and otherwise
transforms files entirely from the Finder right-click menu. The user selects
files in Finder, opens the context menu, picks an operation, and the files are
saved as new files by default. An optional output mode replaces originals
through Trash and Undo. There is no main document window workflow.

Principles:

- **Finder commands.** Users start file operations from the Finder context
  menu. Choosing a preset or format starts the operation immediately. Custom menu entries are
  limited to Resize, Compress and Playback Speed. Other windows collect essential input,
  confirm destructive work, or present results.
- **File replacement.** MacEase keeps the original in place until the
  output is fully written and verified. HatchZip is an exception:
  verified, durable output replaces archive bytes progressively (section 8.5).
  Undo restores replaced originals from the Trash. Permanent deletion and
  in-place HatchZip extraction cannot be undone.
- **Processing and network access.** File processing runs on the Mac. MacEase
  sends no telemetry. It uses the network for update checks, requested media downloads,
  temporary LAN sharing started by the user, and HTML previews granted network access.
  macOS may also download models and assets.
  The v3 enhancement models ship with the app; no runtime model download or
  model-installation UI is required. Other local file operations remain offline.
- **Native.** Apple frameworks first, permissive C libraries where Apple has no
  encoder, and in-house Swift implementations where no permissive library
  exists.

Sections 1–19 define the core architecture and initial v1 scope adopted on
2026-10-21; sections 20–25 and later inline updates extend and supersede
earlier restrictions where noted. Flect is the interaction and functional reference within the explicit
scope below. Windows backend behavior is not an acceptance criterion.

## 2. Platform and tooling

| Item | Decision |
| --- | --- |
| OS | macOS 26.0 or later |
| Hardware | Apple Silicon only (arm64) |
| Language | Swift 6 language mode (`Package.swift` tools-version 6.2), strict concurrency |
| UI | SwiftUI for panels and settings, AppKit for app lifecycle, menu bar and Finder Sync |
| Xcode | Xcode 27 for release builds (macOS 27 SDK); the code must also build with Xcode 26.x |
| Project | XcodeGen `project.yml` committed; `.xcodeproj` is generated and ignored |
| Core logic | Local Swift package `Packages/MacEaseKit`, tested with `swift test` |
| Formatting and lint | `swift format` (bundled with the toolchain) with `.swift-format`, plus `scripts/check-comments.py` (`< 8 words`); warnings are errors |
| License | MIT |
| UI languages | English, Japanese, Simplified Chinese and Korean |

Japanese follows macOS's own terms where macOS has one: Audio is **オーディオ**
(音声 only in speech terms such as 音声認識 and spoken language), and a colour
control or colour choice is **カラー** (画面からカラーを取得, カスタムカラー);
established compounds such as 背景色, 色温度, 色合い and counts such as 8色 keep 色
(ADR 0106). Where macOS's term does not tell people what a control does, plain
wording wins: Redact is **一部を隠す**, a redaction is **隠す部分** and its style is
**隠し方** (ADR 0129). A test lists the replaced variants.

APIs that exist only in the macOS 27 SDK live in one file per feature, wrapped in
`#if compiler(>=6.4)` and `#available(macOS 27, *)`, so the project builds with
Xcode 26 and runs on macOS 26.

## 3. Architecture

### 3.1 Components

| Component | Bundle ID | Sandbox | Role |
| --- | --- | --- | --- |
| `MacEase.app` | `io.github.tky27.MacEase` | No | Menu bar agent (`LSUIElement`); a regular app with a Dock icon and menu bar while a photo or video editor is open (ADR 0104). Receives requests, runs jobs, shows panels, progress, notifications, settings, onboarding. Writes the menu file. |
| `MacEaseFinderSync.appex` | `io.github.tky27.MacEase.FinderSync` | Yes (required for extensions) | Reads the menu file, builds the context menu, forwards the chosen entry and selection to the host by URL. Performs no file I/O on the selection. |

Debug builds use the bundle ID suffix `.dev`, the display name `MacEase Dev`,
the URL scheme `macease-dev` and the support folder `MacEase Dev`, so a
development build and an installed release never register duplicate menus.
App-hosted tests (`MacEaseAppTests`) use a third `DebugTests` configuration
(`.tests`, `MacEase Tests`, `macease-tests`, `MACEASE_INTERACTIVE=NO`; section
18). Bundled isolated helpers and runtime resources (`macease-hatchzip`,
`macease-age`, `ai-audio/`, `upscaler/` and `media-tools/`) ship inside
`MacEase.app/Contents/Resources/` (sections 3.7 and 22–25).

`Packages/MacEaseKit` targets:

| Target | Linked by | Contents |
| --- | --- | --- |
| `MenuCatalog` | App, extension, Engine, Benchmarks | File kind classification by extension, operation and preset identifiers, menu file model (Codable), entry index encoding. No AppKit, no file I/O beyond reading the menu file. |
| `CNative` & `NativeShims` | Formats, Engine | Static C libraries packaged by `scripts/build-deps.sh` into `Packages/MacEaseKit/Native/CNative.xcframework` (section 3.7) plus C interoperability shims. |
| `TOMLBridge` | Engine | Owned C++17 bridge around the vendored single-header `toml++` parser/emitter (sections 3.7 and 8.7). |
| `Formats` | Engine | In-house encoders, decoders and containers (section 3.8). Pure Swift plus `CNative`. |
| `Engine` | App, Benchmarks | Operations, job queue, file commit, history, presets, settings model, Apple framework and helper process integration. |
| `Benchmarks` | CLI (`scripts/bench.sh`) | Release-mode performance and memory benchmark harness (section 16). |
| `MenuCatalogTests`, `FormatsTests`, `EngineTests` | `swift test` | Package unit, format-fidelity and integration test suites (section 17). |

### 3.2 Repository layout

```
App/                      Host app sources, assets, Info.plist, entitlements, String Catalogs
AppTests/                 App-hosted unit and UI-model tests (DebugTests configuration)
FinderSync/               Finder Sync extension sources, assets, Info.plist, entitlements
Native/HatchZip/          Rust helper crate (macease-hatchzip) wrapping pinned hatchzip-core
Packages/MacEaseKit/      Swift package (MenuCatalog, CNative, NativeShims, TOMLBridge, Formats, Engine, Benchmarks) and tests
Tests/                    Standalone harnesses (FinderSync, JavaScriptIsolation, MediaIntegration)
Vendor/*.lock             Pinned versions, URLs and SHA-256 manifests (deps, media-tools, ai-audio, upscaler)
Vendor/AgeBridge/         Go passphrase-encryption helper (macease-age) and module licenses
Vendor/JSONCompare/       Disk-backed ICU natural-order JSON comparison bridge
Vendor/licenses/          Verified license texts for pinned Swift packages and vendored headers
Vendor/patches/           Patches applied to pinned third-party sources
scripts/                  Build, signing, verification, dev/release install, DMG packaging and benchmark scripts
docs/                     guide.md, SPEC.md, adr/, spikes.md and subsystem guides
project.yml               XcodeGen project specification
Makefile                  Developer entry points (see CONTRIBUTING.md)
```

### 3.3 Extension and host protocol

**Menu file.** The host writes `~/Library/Application Support/MacEase/menu.json`
(mode 0600) at launch and whenever settings, language or capability
availability change. The extension reads it through the sandbox entitlement
`com.apple.security.temporary-exception.files.home-relative-path.read-only`
with the value `/Library/Application Support/MacEase/` (debug:
`/Library/Application Support/MacEase Dev/`). Verified in the spike (see
`docs/spikes.md`). The extension re-reads the file only when its modification
date changes.

Menu file content:

```json
{
  "schema": 4,
  "catalogVersion": "SHA-256 of a length-prefixed encoding of entries, moreTitle and commands",
  "token": "64 hex characters",
  "hostAvailable": true,
  "moreTitle": "More",
  "commands": [
    { "group": "command.preview", "title": "Show Finder Preview", "placement": "primary" },
    { "group": "command.newFile", "title": "New File", "placement": "primary",
      "leaves": [{ "preset": "txt", "title": "Text" },
                 { "preset": "md", "title": "Markdown" }] },
    { "group": "command.copyPath", "title": "Copy Path", "placement": "primary" },
    { "group": "folder.downloadMedia", "title": "yt-dlp…", "placement": "finder" }
  ],
  "entries": [
    { "op": "image.resize", "preset": "percent-50", "kind": "image", "path": ["Resize", "50%"],
      "separatorBefore": false, "operationSeparatorBefore": false,
      "groupID": "image.resize", "placement": "primary" }
  ],
  "kinds": { "image": { "title": "Images" } }
}
```

- `entries` lists every visible menu leaf in display order, already localized
  in the host's UI language and already filtered by settings and capabilities
  (hidden items, Apple Intelligence availability).
- `path` gives the localized submenu titles from the kind level down to the leaf.
  Different operation IDs can share a submenu, such as Rotate and Convert.
- `separatorBefore` marks a preset-group boundary at that leaf's parent level;
  `operationSeparatorBefore` marks a boundary between operation clusters.
  After filtering, the renderer keeps group boundaries between surviving groups
  without leading, trailing, or repeated separators. Separators have no action
  or entry index. Section headers are not used.
- Every entry carries a required `placement`: `finder` (directly in Finder's
  context menu), `primary` (the MacEase submenu) or `more` (the final More
  submenu). Section 4.2 describes the arrangement that produces it.
- `commands` lists the Commands rows (section 4.5) in display order. Each row
  names its group, a localized title and a placement. Host command groups use
  the `command.` prefix; other groups, such as `folder.downloadMedia`, refer to
  operation entries. Optional `leaves` list the localized choices of a command
  submenu, each with a `preset` that the request carries.
- The host omits a command row it cannot offer: Update without a known newer
  release and New File without enabled templates.
  The host rewrites the menu file whenever one of these conditions changes.
- The catalog hash covers the complete ordered entries, including grouping,
  placement, parameter values, visibility, and selection constraints, plus
  `moreTitle` and every command row and leaf. Each field is hashed with a
  64-bit big-endian length prefix, an absent value uses length −1, and lists
  are preceded by their counts, so titles cannot imitate a field boundary and
  an absent value differs from an empty one. Kind titles are not hashed.
  Editable menu values are published with their stable slot IDs and resolved
  parameters. Leaf constraints include minimum and maximum per-kind counts and
  applicable source and target formats. The host validates the parameters again
  before execution. `resizeValue` carries the resolved integer percentage or
  pixel edge for its stable resize slot; `targetBytes` carries decimal
  compression bytes.
- `token` is generated once from 32 random bytes on first launch, persisted by
  the host, and rotatable in Settings > Advanced.

If the menu file is missing, unreadable, uses an unsupported schema (including
schemas 1 to 3), or has a `catalogVersion` that does not match its content, the
extension shows a single item, "Open MacEase", which opens `macease://open`.
The host rewrites the file at launch, so a schema-3 file left by an older
version is replaced on the first launch after an update. The host shows Welcome
if onboarding is incomplete, otherwise Settings. This route never runs an
operation.

**Menu construction.** Finder Sync copies menu items and keeps only title,
image, action and `tag`; `representedObject` is lost (verified). Each menu the
extension builds takes a fresh contiguous tag range: operation entries first,
then one tag per command action. The per-process counter starts at a random
value between 1 and `Int32.max / 2` and never wraps; when a build would pass
`Int32.max`, the extension shows only Open MacEase. The extension retains the
last eight builds, and a tag resolves only within the build whose menu showed
it, carrying that build's catalog version. A click on a menu shown before the
menu file changed therefore sends the old version and receives the stale-menu
notification. Action handlers run off the main thread (verified: isolating the
class to the main actor crashes the extension). They only read `sender.tag`,
read the selection from `FIFinderSyncController`, build the URL, and call
`NSWorkspace.shared.open`.

**Request URL.**

```
macease://run?v=<catalogVersion>&e=<entryIndex>&t=<token>&path=<path>&path=<path>…
```

- Built with `URLComponents` and `URLQueryItem`. Verified with 5,000 paths
  (670 KB URL) containing `&`, `#`, `%` and Japanese characters.
- The host processes URLs in `NSApplicationDelegate.application(_:open:)`,
  including the URL that launches it.
- The host rejects a request whose token does not match, logs it, and shows
  nothing else. A request whose `v` differs from the current catalog version is
  rejected with a notification asking the user to retry.
- For a container menu (right-click on a folder background), the single path is
  `FIFinderSyncController.targetedURL()`.
- Every request path, in run and command requests alike, must be absolute,
  contain no NUL and no `.` or `..` component. Repeated and trailing slashes are
  removed before the host calls `lstat` or touches the file system, so a
  trailing `/` or `/.` cannot defeat symbolic-link refusal.
- URL hosts compare case-insensitively through one shared rule for `run`,
  `open`, `update`, `preview` and the Finder commands.

`macease://update?t=<token>` opens the host's single Update window. It requires
exactly one token matching the current menu file and an available host. The
host shows the window only while a newer release is known. It needs no catalog
version, entry index or selection, and never starts jobs or writes history.

`macease://preview?t=<token>` turns the saved Finder Preview setting on when it
is off and off when it is on (section 25.1). Like Update, it requires exactly
one matching token and an available host, without a catalog version, selection
payload, job or history record. The extension sends only the token for Update
and Preview and does not read the Finder selection for them; the host never
treats either route as a Finder command request.

```
macease://<command>?t=<token>&v=<catalogVersion>[&preset=<preset>]&path=<path>…
```

The Finder commands of section 4.5 use the hosts `newfile`, `copypath` and
`openterminal`. A command request requires exactly one token matching the
current menu file, an available host, exactly one `v` equal to the
current catalog version, at most one `preset`, and at least one valid `path`.
The command and preset must be one the current menu file publishes; otherwise
the host shows the stale-menu notification. Folder destinations are checked
again in the host as existing directories that are not packages. Rejected
requests (malformed URL, wrong token or unavailable host) are logged and show
nothing else.

**Threat model.** The token stops web pages and documents from triggering
operations through the URL scheme. Local processes running as the same user can
already modify the user's files and are out of scope. Permanent deletion normally requires a confirmation alert. The authenticated
`archive.hatchExtract` action is the sole exception: it immediately consumes
the selected archive through its durable extraction protocol without an alert.
Automatic duplicate retention can move verified redundant copies to the Trash
under the saved keep policy. It never authorizes permanent deletion.

### 3.4 Job engine

- A request becomes a **batch** of **items** (one per input file, or one item
  for multi-input operations such as PDF merge or archive creation).
- Items run concurrently up to `max(1, activeProcessorCount / 2)` for CPU-bound
  work. Hardware video encodes (VideoToolbox H.264, HEVC, HEVC with alpha) run
  one at a time. Software encodes (libvpx, libaom, ProRes on chips without a
  ProRes engine) count as CPU-bound.
- Each item reports progress in [0, 1]. Batches can be cancelled from Activity
  or the menu bar; cancellation stops running items, removes their staging files and leaves
  originals untouched. HatchZip uses a separate durable path: cancellation pauses
  extraction, preserving extracted files and recovery state.
- Each item ends as `succeeded`, `skipped(reason)` or `failed(error)`. One item
  failing never stops the rest of the batch.

### 3.5 File commit model

Each operation resolves to one commit mode before processing. Settings > General
has **Saving Results** with two **Save results** choices:

- **Save as new file** (default). Transform operations use Derived commits.
- **Replace original (move original to Trash, Undo)**. Transform operations use
  the Replace sequence below.

The default applies to new installs and existing installs without an explicit
saved output-mode choice. A saved choice is preserved. Each batch snapshots
its resolved mode and settings, so later Settings changes cannot alter a job.
The photo/video editor chooses this mode per save through its split Save button,
independently of the global setting (section 8.1.1).
Finder Preview is read-only and writes no files. History records of the
removed `text.edit` operation from version 3.1.0 still load, display as
**Edit Text** and remain undoable.

**Transform** in section 8 means this switch applies. It covers image resize,
compression, conversion, rotation, flip, border trimming, background editing,
and metadata stripping; video resize, trim, compression, rotation, flip,
frame-rate changes, remove audio, and container conversion; audio conversion,
compression, normalization, and trim; PDF compression, rotation, password changes,
watermarks and page numbering; text encoding,
line endings, line operations, and JSON formatting or sorting.

Exports, extracts, and reports keep their inputs regardless of the switch,
except explicitly requested HatchZip in-place extraction (section 8.5).
These include RAW/DNG conversion, image-to-PDF, video animations,
thumbnails, extracted audio, subtitles from audio or video, video background
exports, OCR files, structural text conversion and derive-to-TXT, PDF merge,
page images, text, page extraction and split, archives,
folder trees, Analyze exports, and saved text results. Rename, Clipboard,
Report, and Trash retain their own semantics.

Resolved commit modes:

| Mode | Behavior |
| --- | --- |
| **Replace** | The output takes the original's place. The original goes to the Trash. |
| **Derived** | New files or folders are created next to the original. The original is kept. |
| **Rename** | The file is renamed. No content changes. |
| **Clipboard** | The result is copied to the pasteboard. No files change. |
| **Report** | The result is shown in a panel, optionally saved as a derived file. |
| **Trash** | Verified candidates are moved to the Trash after review or a saved duplicate keep policy. Permanent deletion always requires an alert. |

**Staging.** Outputs are written to a directory obtained from
`FileManager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)`,
where `destination` is the resolved output location. Staging is on that volume
and outside the user's folder (so cloud-synced
folders never see partial files). Staging is removed on success, failure and
cancel. Stale staging directories from a crash are removed at host launch.
Failed removals remain registered for later sweeps and launches; only successful
removal or confirmed absence clears a staging path. Sweeps never remove live staging.
An unreadable registry blocks new staging until it can be loaded, preserving
existing recovery records. Before a save with a redaction writes into a staging
directory, the engine checks that the directory belongs to the user, grants no
group or other access and has no ACL allow entry, and fails the item otherwise
(ADR 0103).

**Verification before commit.** The output must be non-empty and must open with
the decoder for its type (ImageIO source with at least one image, AVAsset with
a playable track or the in-house demuxer, archive listing, PDFDocument, valid
UTF-8 or target encoding for text).

**Replace sequence.**

Before an operation reads a non-directory input, the engine records its size
and modification date. Folder inputs are not stamped: folders never replace.
Replacement commit sections and their history records are serialized. Within
one coordinated write, the engine compares the current input stamp with that
scan stamp before cloning, Trashing or replacing the original; a changed input
is skipped as `changedSinceScan`.

1. If the output name equals the original name: clone the original
   (`clonefile`, falling back to copy on non-APFS volumes) into the item's
   staging directory under its own name, move the clone to the Trash with
   `trashItem` and record the resulting URL, then
   `FileManager.replaceItemAt(original, withItemAt: output)` (ADR 0007). Masked
   output uses `.usingNewMetadataOnly`, so the original's extended attributes
   stay with the original in the Trash; before the swap, the staged output
   takes the original's group, permission bits without setuid, setgid or
   sticky, and ACL, so the published file
   is never more permissive than the original (ADR 0103). Before it goes to the
   Trash, the clone takes the original's group, mode and whole ACL, inherited
   entries included, and loses any ACL it acquired when the original has none,
   so Undo restores the original's access; if they cannot be applied, the
   commit fails before the original is touched.
2. If the output name differs (extension changes): move the output to its final
   name next to the original, then move the original to the Trash and record the
   resulting URL. A crash between the steps leaves both files, never neither.
3. On volumes without a Trash (`trashItem` throws `NSFeatureUnsupportedError`),
   the original is kept and the output is committed as a derived file.

A case-only output name on a case-insensitive volume uses the same-name
replacement sequence, followed by a case-change move. If that move fails, the
replacement remains committed at the original name with a warning and its
Trash URL recorded. A failure to stamp any committed output must not discard
its history record; undo skips an output whose stamp is unavailable.

All commits go through `NSFileCoordinator` so iCloud Drive and File Provider
locations stay consistent; reading a dataless cloud file downloads it first.
Replace, derived, rename, removal and undo check cancellation inside the
coordinated section immediately before the first mutation. Once a mutation
starts, its commit or rollback completes without another cancellation check.

**Derived names.** Outputs are created in the source's parent folder. `stem`
means the source name without its last extension, and `ext` is the retained
source extension. Conversion uses the selected target extension. Names follow
Flect's derive rules for corresponding operations:

| Operation | Candidate name before collision numbering |
| --- | --- |
| Resize, compress, rotate, trim | `stem_resized.ext`, `stem_compressed.ext`, `stem_rotated.ext`, `stem_trimmed.ext` |
| Image, video, audio, or structural text conversion; derive-to-TXT | `stem.<target>` |
| Remove metadata; image background | `stem_clean.ext`; `stem_keyed.png` for Remove or Color Key, with the resolved extension for other background edits |
| OCR; thumbnail; subtitles | `stem_ocr.txt`; `stem_thumbnail.png` or `.jpg`; `stem.srt`, `.vtt`, or `.txt` |
| Text encoding | `stem_utf8.ext`, `stem_utf8bom.ext`, `stem_utf16.ext`, `stem_sjis.ext` |
| Line endings; JSON | `stem_lf.ext`, `stem_crlf.ext`; `stem_pretty.ext`, `stem_min.ext`, `stem_sorted.ext` |
| Line operations | `stem_sorted.ext`, `stem_unique.ext`, `stem_nonempty.ext`, `stem_trimmed.ext` |
| Base64 | Encode `name.ext.b64`; decode `name.ext` from `name.ext.b64` or `name.ext.base64`, otherwise `name.ext.decoded` |
| PDF merge | `first-ordered-stem_merged.pdf` beside the first ordered source |
| PDF password addition or removal | `stem_protected.pdf` or `stem_unlocked.pdf` |
| PDF watermark or page numbering | `stem_watermarked.pdf` or `stem_numbered.pdf` |
| PDF page images | One page: `stem.png` or `stem.jpg`. Multiple pages: `stem_pN.png` or `.jpg`, with N padded to the total page-count width |
| PDF text; archive extraction | `stem.txt`; directory `stem` |
| Folder compression | `folder-name.zip`, `.7z`, `.tar`, or `.tar.gz`, with the folder retained as the archive root |

For `.tar.gz` extraction, both suffixes are removed. Folder compression keeps
the complete folder name, so `project.v1` produces `project.v1.zip` (ADR 0025).
MacEase-only edits use explicit suffixes such as
`_flipped`, `_normalized`, `_fps30`, `_silent`, `_cropped`, and `_background`.
Video animation exports use `stem.gif`, `stem.webp`, or `stem.apng`.
Other multi-output exports use a named derived folder or the page naming rule
in section 8.6.

If any directory entry, including a dangling symbolic link, occupies a
candidate, append ` (2)`, ` (3)`,
and so on before the last file extension. For directories, append the suffix
to the full name, so `trip.2026` becomes `trip.2026 (2)`. A same-format
conversion therefore never writes back to its source in new-file mode.
Renamed Replace outputs use the same collision rule. Naming checks and the
no-replace final move run inside commit serialization and file coordination.
A concurrent collision always advances to the next suffix, even if the
colliding entry disappears. Naming traversal checks cancellation. No existence-check race
can authorize overwriting an occupied path.

**Exclusive publication.** Derived outputs (single and grouped),
different-name Replace outputs, renames, new files and Undo restores
publish through one exclusive step. On volumes that support it, this is
`renamex_np` with `RENAME_EXCL`; a cross-volume staging move (`EXDEV`) keeps its
existing `FileManager` move without overwriting. When the volume returns
`ENOTSUP` or `EOPNOTSUPP` (exFAT and FAT32 on macOS 27.2.1), the publisher
reserves the final name with an exclusive `open` or `mkdir`, confirms the
reservation's identity and renames over it. An occupied name advances the
collision numbering; a failure names the destination path and removes only a
reservation that still matches the one it created. `docs/spikes.md` records the
remaining interval between the reservation check and the rename. Same-name
Replace keeps its clone, Trash and `replaceItemAt` sequence.

**New files.** `folder.newFile` creates one file from a built-in template in
the target folder: Text (`.txt`, empty), Markdown (`.md`, empty), Rich Text
(`.rtf`) or Word (`.docx`); the RTF and DOCX templates are minimal documents
written through `NSAttributedString`. The name is the localized **Untitled**
plus the template extension, numbered like other Derived names, and is never
published over an existing file, folder or dangling link. Verification uses a
separate new-file check: Text and Markdown may be empty, while RTF and DOCX
must open as their document type, chosen by the final file name. This is the
only template exception to the non-empty output rule. Empty results are also
valid for line operations and Base64 files; other transforms, exports and
reports keep it. The file is recorded as Derived; Undo moves an unchanged file to the
Trash and skips an edited one. Targets that are not folders, are packages or
are symbolic links are skipped, and unwritable folders fail with a permission
error.

Report Save and Analyze Export use a save panel to choose a folder and name.
They stage on the destination volume and verify the selected encoding and
format, then use the Derived commit path
and record an undoable batch. Existing files are never overwritten. The save
panel (shared with the archive browser's single-file export) says "Existing
files are never replaced. Choose a name that isn’t taken." and, when Save is
clicked on a name that exists (a link included), refuses it before AppKit can
ask to replace it: its delegate returns no name from
`panel(_:userEnteredFilename:confirmed:)` and shows Foundation's
`NSFileWriteFileExistsError` text with "Choose another name." on the panel, so
the panel stays open. A file that appears after the panel closes takes the
available-name rule at publication, and the host tells the user the final
name when it changed (ADR 0106).

**Preservation.** These rules apply to both output modes unless explicitly limited.

- Creation date, modification date, Finder tags and Finder comment are copied
  to the output. Masked output keeps neither Finder tags nor the Finder
  comment, and its inherited metadata follows the masked output rules of
  section 8.1.2 (ADR 0103).
- Local image, video and audio conversions, edits and compression omit
  embedded descriptions in both modes (ADR 0118). Do not copy GPS, camera
  details, EXIF, XMP, IPTC, titles, artists, album art or other descriptive
  tags from the source. Their omission never warns or blocks replacement.
  Keep technical data for correct display, playback and decoding, including
  color profiles, orientation, frame timing and track settings. Encoders
  can generate their own fields. Remove Metadata still removes only the
  fields requested. When an image already meets a size target, remove tags
  only if this requires no lossy re-encoding and the result fits the target.
  A skipped operation leaves the file untouched.
- Pixel rotation sets EXIF Orientation to 1.
- ISO 21496-1 and Apple HDR gain maps are kept for HEIC and JPEG outputs
  through ImageIO auxiliary data, including their calibration metadata.
  Geometry edits transform the map at its own resolution. Encoding verifies
  map dimensions, pixel samples and calibration values before replacement,
  including nested ISO channel metadata. Core Image decodes ISO RGB maps
  whose ImageIO payload exposes planar YCbCr without raster bytes; color
  management is disabled and ImageIO writes packed RGB auxiliary samples.
  If ImageIO exposes the same planar auxiliary image with both ISO and
  Adobe channel metadata, read and verify each calibration (ADR 0114).
  Explicit auxiliary orientation takes precedence over the base orientation,
  and pixel transforms normalize both to upright (see
  `adr/0012-gain-map-calibration-and-raster-decoding.md`).
  Unreadable or unsupported maps fail with a typed error. Background changes
  and added canvas pixels, including non-right-angle rotations and letterbox
  presets, refuse HDR replacement until neutral gain can be derived reliably.
  When the resolved image output cannot preserve HDR, Save as New File uses
  the same high-quality tone mapping as Convert > SDR and reports a visible
  warning. Replace refuses before writing, explaining the HDR loss and
  suggesting Save as New File or Convert > SDR. This also covers operations
  whose geometry cannot preserve gain maps. Flattening an alpha-bearing HDR
  base also tone-maps first, before compositing onto the configured background.
  Unsupported map decoding still
  fails safely. See ADR 0010 for bounded raster support and ADR 0019 for the
  output-mode policy.
- Image outputs that cannot retain actually used transparency are flattened
  onto the configured Images custom background color (white by default) only
  when the resolved mode retains the original, with a visible warning.
  Replace refuses before writing and suggests Save as New File. Fully opaque
  alpha channels do not trigger refusal or a warning.

**Deletions.** Duplicate and empty-folder removal move items to the Trash by
default. Permanent deletion is an opt-in setting and always asks for
confirmation in an alert.

**HatchZip exception.** `archive.hatchExtract` does not use Replace, Trash, or
ordinary temporary staging. It reserves a collision-safe permanent folder on the
source volume, validates the archive, and durably publishes each extracted unit
before releasing its source bytes. Its private session records and upstream
checkpoints survive pause, failure, app exit and ordinary staging/history cleanup.
Completed extraction records are not undoable. RAR extraction, ZIP member
exports and new extractions of archives whose names need CP932 retain the
ordinary Derived behavior. See section 8.5 and ADRs 0040 and 0083.

### 3.6 History and undo

- History keeps the last 100 batches in
  `~/Library/Application Support/MacEase/history.json`, with recent appends in
  the adjacent `history.journal`. Existing version-1 snapshots remain readable
  without migration steps. Both files have owner-only permissions. Historical
  batches for retired operations (`files.move`, `text.edit`, `image.traceSVG`,
  `files.finish`, `jar.decompile` and `image.iconSet`) still load under their
  localized titles and remain undoable through their recorded Rename and Derived
  entries. Undo restores a same-volume move to its
  original path or moves an unchanged cross-volume copy to the Trash.
- Each record holds the operation, time, and per item: original path, Trash URL
  (replace), output path, rename old and new names, and a commit-time output
  stamp. File stamps contain size and modification date. Rename stamps also
  contain filesystem device and inode identity. Replace and removal records
  include a Trash stamp with device, inode, size and modification date, captured
  while the commit holds its naming lock. Folder Trash stamps include the
  bounded summary described below.
- Replace, derived and rename output stamps are captured inside the same
  coordinated write and naming lock as their mutations, and returned with the
  commit results. Later edits must not become the undo baseline. A stamp failure
  still records the committed output with an unavailable stamp.
- Known limit: a crash after a Replace is published and before its record is
  written leaves the original in the Trash without an Undo entry. No data is
  lost. Two fixes were rejected in review because each could misdirect Undo.
- Known limit: two MacEase instances sharing one support folder can truncate
  each other's history appends. Finder requests reach the running instance.
- Folder stamps contain a bounded summary, never a persisted descendant list:
  descendant count, total size, latest modification date, and an
  enumeration-order-independent hash of relative paths, types, sizes,
  modification times and modes. Symbolic links are not followed. Unreadable
  children contribute path/error markers and an unreadable count; an
  incomplete summary cannot authorize undo. Root stamp failures leave a
  record without a stamp. Summaries scan descendants without retaining them.
- Undo refuses a batch that is still running, without consuming any entries.
  The menu hides Undo until that batch finishes. Appending new entries resets
  the record's undone flag so pending entries cannot be hidden.
- Undo and commits share one gate. Each undo item holds the committer's naming
  lock and coordinates all affected paths together. Stamp and occupancy checks,
  moves and rollback run inside that single exclusive write section.
- Undo works per batch. For each item it moves the original back from the Trash
  and moves the output to the Trash (replace), moves derived outputs to the
  Trash (derived), or renames back (rename). An item is skipped with a reason
  when its Trash URL no longer exists, its Trash identity or metadata changed,
  its Trash stamp is missing, the original name is occupied, or its output
  stamp changed, is missing or cannot be verified. Legacy replace and removal
  records without Trash identity stamps load but cannot restore files. A case-only replace
  must not mistake its own output for an occupied original name.
- Rename undo also skips a different filesystem identity, even with matching
  size and modification date. Legacy rename records without stamps and legacy
  folder records without summaries load but are skipped. File stamps do not
  hash contents; edits preserving both size and modification date are outside
  their detection guarantee.
- Sequential renames record parent identities and use `rename-intent.json`
  for both commit and Undo. A chain or cycle is one unit for conflict checks
  and recovery. An unreadable or unresolved intent blocks file changes.
  Read-only work such as checksums neither waits for nor retries recovery.
  History compaction and orderly termination remain available. Keep the
  intent intact and retry recovery under the commit gate before the next
  mutation. Section 8.4 describes the order of moves.
- An undo attempt consumes restored and skipped entries; only failed entries
  remain retryable in that batch. If saving history fails after a restore,
  refresh Recent from the in-memory record and report the restored count,
  the first failure or skip, if any, and the history error together. Show
  the message in the app if a notification cannot be delivered. A failure
  before any restore must not claim that files moved.
- Replace and removal records append newline-delimited JSON deltas with
  increasing sequence numbers. The journal and its containing directory are
  synchronized before the commit gate is released. Each delta holds only the
  newly committed entries and their batch metadata, so a batch writes bytes
  proportional to its records instead of repeatedly rewriting growing history.
  Other records may be coalesced for up to one second and are flushed at batch
  completion. Failed appends remain pending for retry. A persistence failure
  blocks later file commits, including Derived, until a pre-commit retry
  synchronizes the pending history. Failed retries return a typed history
  error before replacing, renaming, trashing, deleting, or creating outputs.
  Multi-file operations record each mutation before attempting the next file.
  The throttle permits delayed writes, not bypassing a known persistence failure.
- Batch completion, launch recovery and orderly quit compact history. A staged
  snapshot containing the applied sequence is synchronized, atomically renamed
  over `history.json`, and its directory synchronized before resetting and
  synchronizing the journal. Replay ignores already checkpointed sequences,
  applies later sequences exactly once, and ignores only an unterminated final
  record. That torn suffix is removed before further appends. Complete malformed
  records or missing sequences block further mutations without discarding the
  recovery files. Compaction stays synchronous on the history actor; undo and
  commits retain their shared gate. Failed snapshot writes remain retryable,
  and undo or clear changes must reach a snapshot before later durable appends.
  These guarantees cover application crashes and forced termination, not
  hardware power loss. See ADR 0020.
- Normal application termination stops new requests, snapshots and cancels pending
  jobs, and waits asynchronously up to five seconds for their cleanup. A timeout
  is logged; remaining staging stays registered for launch recovery. Accepted
  undo requests still finish without this timeout. An engine termination barrier
  then waits for the current commit and its record, seals further commits and undo, and
  flushes history. AppKit defers termination until this completes off the main
  actor. A flush failure cancels termination and allows a retry. Forced process
  termination and crashes cannot provide this orderly shutdown guarantee.
- The completion notification offers **Undo** and **Show in Finder**. The menu
  bar shows the last 10 batches with Undo.
- A batch produces at most one notification under section 6, whatever its size.
- New-file transforms use Derived history records, including the actual final
  path and commit-time stamp. Undo removes the created output by moving it to
  the Trash and leaves the source untouched. Staging, verification, history
  flush, cancellation, and stamp checks are never bypassed for new-file mode.

### 3.7 Native dependencies

The isolated download runtime includes MIT-licensed QuickJS-NG 0.18.0, built
from source with a solver-only CLI and pinned by SHA-256 in
`Vendor/media-tools.lock` (section 22), alongside CPython 3.14.10, OpenSSL
3.5.10, FFmpeg 9.0.3, LAME 3.100, libvpx 1.17.0, dav1d 1.5.5 and Opus 1.6.1.
Its patch, CLI source and license accompany
the source distribution. The same manifest pins the Unlicense yt-dlp 2026.12.12
source distribution and the matching EJS 0.9.0 package.

Libraries linked into MacEase are permissively licensed and compatible with MIT
distribution. Sections 22–25 permit separately licensed isolated tools and
models; these are not linked-library license exceptions. Versions are
the latest stable release at implementation time, pinned by version, source URL
and SHA-256 in `Vendor/deps.lock`. `scripts/build-deps.sh` downloads, verifies,
builds arm64 static libraries with deployment target 26.0 and packages them as
`Packages/MacEaseKit/Native/CNative.xcframework` (ignored by git, with build intermediates under `Vendor/build/`, cached in CI).
`Package.swift` fails with a message pointing to the script when they are missing.
The exception is toml++ 3.5.1, whose single header is committed in the
`TOMLBridge` target and compiled by SwiftPM as C++17. Its exact source URL and
SHA-256 are pinned in `Vendor/deps.lock`; it needs no download or xcframework.

| Library | License | Purpose | Build notes |
| --- | --- | --- | --- |
| libwebp 1.6.0 (+ libsharpyuv, demux, mux) | BSD-3-Clause | WebP and animated WebP encode and decode, ICC via WebPMux | CMake |
| libavif 1.4.2 | BSD-2-Clause | AVIF encode and decode | CMake, with dav1d and libaom |
| libaom 3.15.3 | BSD-2-Clause + AOM Patent License 1.0 | AV1 encoding for AVIF stills | CMake |
| dav1d 1.5.5 | BSD-2-Clause | AV1 decoding (AVIF fallback, AV1 video on chips without hardware AV1) | Meson and Ninja |
| libjxl 0.13.0 (+ Highway, Brotli 1.2.1, skcms) | BSD-3-Clause, Apache-2.0 (Highway), MIT (Brotli), BSD-3-Clause (skcms) | JPEG XL encoding | CMake, bundled third_party at the commits libjxl pins |
| libvpx 1.17.0 | BSD-3-Clause + patents | VP8 and VP9 encode and decode, including alpha | configure with an explicit `--target=arm64-darwin*-gcc` |
| libopus 1.6.1 | BSD-3-Clause | Opus encode and decode | CMake |
| libogg 1.3.6, libvorbis 1.3.7 | BSD-3-Clause | Ogg paging, Vorbis encode and decode | CMake |
| libFLAC 1.5.0 | BSD-3-Clause | FLAC encode | CMake, library only (the command line tools are GPL and are not built) |
| libarchive 3.8.11 | BSD-2-Clause | Archive read and write | CMake with zlib and bzip2 from the SDK, plus xz and zstd. iconv, libxml2, expat and OpenSSL off |
| xz (liblzma) 5.8.4, zstd 1.6.0 | 0BSD, BSD-3-Clause | libarchive codecs | CMake |
| libdeflate 1.26 | MIT | Optimized DEFLATE for PNG and ZIP | CMake |
| toml++ 3.5.1 | MIT | TOML parsing and emitting | Official single-header release, C++17 behind an owned C bridge |
| ICU 78.3, Apple ICU 76 data | Unicode-3.0 | Bounded natural JSON comparison across known macOS collation generations | Filtered static data and adapted disk-backed iterators (ADR 0032) |
| Swift CoreFoundation comparison shell (`28249ced`) | Apache-2.0 with Swift Runtime Library Exception | Preserve Foundation natural-order semantics | Adapted behind the JSON comparison C bridge; source revision pinned |

Archive readers register decompression filters explicitly, and every
registration must return `ARCHIVE_OK` before a source opens (ADR 0083).
General readers enable gzip, bzip2, xz and zstd only; ZIP-based document
validation enables none. No reader enables program filters or a filter that
can fall back to an external executable, so no archive operation starts a
decompressor process. ZIP's own compression methods belong to the ZIP format
reader and need no outer filter.

Swift packages are pinned with `exact:` in `Packages/MacEaseKit/Package.swift`
and recorded in the committed `Package.resolved`. Their license texts, checked
against the pinned checkouts, live in `Vendor/licenses/`.

| Package | Version | License | Purpose |
| --- | --- | --- | --- |
| swift-cmark (cmark-gfm 0.29.0.gfm.13) | 0.9.0 | BSD-2-Clause, with MIT-licensed parts | CommonMark and GFM Markdown to HTML |
| Yams (bundles libyaml at `acd6f6f`) | 6.2.2 | MIT (Yams and libyaml) | YAML parsing and emitting |

`scripts/generate-notices.sh` builds `THIRD_PARTY_NOTICES.txt` from
`Vendor/deps.lock`, the license and patent files of each source, and the Swift
package licenses. It rejects unreviewed native license identifiers, malformed
checksums, duplicate pins and Swift packages missing from the notice list.
It checks the Swift versions and vendored toml++ digest, regenerates notices
even on a native cache hit and replaces the output only after success.
The toml++ MIT license is stored in `Vendor/licenses/tomlplusplus/`.
An optional output path permits validation without rewriting build artifacts.
The app shows the generated notices in Settings > About.

**Source policy.** GPL, LGPL, and AGPL sources, including FFmpeg, LAME, gifski,
pngquant, libimagequant, and Clop, may be read to study architecture and
algorithms. Their code must never be copied, translated, adapted, or incorporated
into MacEase source or linked libraries. Section 22 explicitly permits isolated
LGPL FFmpeg executables and their required LGPL dependencies for downloads,
under section 23 local MP3 encoding, and under section 25.3 decoding local
media the native engine cannot read into a staged intermediate. Keep them
separate processes with corresponding source and license notices. Section 24 additionally permits the
unmodified standalone GPL-2.0-only gallery-dl runtime through its public CLI,
with its own license and exact corresponding source. Never link or incorporate
its GPL implementation into the MIT app. Local enhancement uses separately
licensed models and isolated native audio executables as specified in section
24.3; it does not incorporate GPL-family implementations. This supersedes ADR 0004's prohibition on reading those sources.

Flect is Apache-2.0 and is the interaction reference. Its developer's permission
to study or reuse it does not replace license terms. MacEase independently
implements the design in Swift and reuses only facts and data, such as extension
lists, menu taxonomy, and preset values. No Flect code or assets are reused.
If code is ever copied, retain the Apache-2.0 license and applicable notices,
mark modifications, and include NOTICE and attribution in
`THIRD_PARTY_NOTICES.txt` as required by the license and project policy.
See `adr/0013-flect-style-menu-first-direction.md`.

The bundled `swiftoffice` command exports PPTX, DOCX and XLSX offline.
Build the standalone arm64 executable from SwiftOffice commit
`a0c4c03b3b98f9bb8d0a86212277e091e979ec1a` pinned by SHA-256 in
`Vendor/deps.lock`. Its Swift package has no third-party package dependencies.
Include its MIT license and Unicode License V3 notice for Unicode data
in `THIRD_PARTY_NOTICES.txt`. Sign it with Hardened Runtime, library
validation and no extra entitlements.

The bundled HatchZip helper uses `hatchzip-core` 0.1.10 at commit
`e56b4ceca0d28e967ce04834895e693c84a2a7a0` (MIT OR Apache-2.0), with UnRAR
disabled. Its source archive is pinned in `Vendor/deps.lock`; its Rust
dependencies are locked and their notices accompany the helper. The helper
bundles Zstandard 1.6.0 through zstd 0.14.5, zstd-safe 8.4.0 and zstd-sys
2.2.0. The Rust wrappers use BSD-3-Clause, and zstd-sys supplies both
BSD-3-Clause and BSD-2-Clause notices.

The v3 toolkit resources are built with `make toolkit`: `build-age.sh`,
`build-ai-audio.sh` and `build-upscaler.sh` under `scripts/`. `make bootstrap`
also installs missing Go and Python 3.11 and builds the toolkit before project
generation. `make media-tools` rebuilds the isolated download runtime.

| Resource | Pin and license | Distribution boundary |
| --- | --- | --- |
| gallery-dl | 1.32.20, GPL-2.0-only; source SHA-256 and runtime dependencies in `Vendor/media-tools.lock` | Unmodified private-Python CLI, own license and matching source in media-tools |
| age bridge | Official age v1.3.2, BSD-3-Clause; `Vendor/AgeBridge/go.mod` and `go.sum` | Separate `Contents/Resources/macease-age` executable and dependency notices |
| Swin2SR classical SR ×2 | Revision `cee1c923c6a37361c6e5650b65dcf4be821e5d52`, Apache-2.0; `Vendor/upscaler.lock` | `Contents/Resources/upscaler/Swin2SR.mlmodelc`, model card and license |
| Native audio inference | sherpa-onnx 2.0.1, Apache-2.0, commit `af2d8d81dbfa61c4cea4c568da78f3982edca005`; ONNX Runtime 1.28.2, MIT | `Contents/Resources/ai-audio`, two native executables, dylib and third-party notices |
| GTCRN / Spleeter 2stems | MIT models; hashes, sizes and provenance evidence in `Vendor/ai-audio.lock` | Bundled ONNX models, validation report, manifest and licenses |

Audio runtime distribution includes Eigen 5.0.1 MPL-2.0 corresponding source
and all runtime notices. Spleeter adoption requires exact comparison against
Deezer's original checkpoint and the metadata-only 44,100 Hz correction; the
archive/checksum-index discrepancy is documented in `docs/ai-audio.md`.
The build-only Python environments and PyTorch/Transformers conversion code
are not inference dependencies shipped for these features. Build scripts may
fetch pinned resources; application inference never downloads models.

### 3.8 Format implementations

Independent codecs and containers live in `Formats`; isolated MP3 output lives
in `Engine`. Each has independent output tests. SSIM is computed on the luma
channel against the source.

| Component | Scope | Algorithm | Done when |
| --- | --- | --- | --- |
| MP3 output | MPEG-1 Layer III, 44.1 and 48 kHz, mono and stereo, CBR 64/96/128/160/192/224/256/320 kbps and VBR quality 0–9 | Independent bundled FFmpeg/libmp3lame process; section 23 supersedes the former in-house encoder | AudioToolbox decodes every frame without error; on the music fixture at 192 kbps the segmental SNR is at least 20 dB and bandwidth is at least 16 kHz; encoding runs at least 20× real time on M1 |
| GIF encoder | Single and animated | Color quantization in Oklab (Wu initial palette refined by k-means), global or per-frame palettes, Floyd–Steinberg or ordered dithering (setting), transparent-pixel frame differencing, LZW | ImageIO decodes it; SSIM ≥ 0.93 on the gradient video fixture at 256 colors with dithering; output is smaller than ImageIO's GIF output for the same frames |
| PNG lossy quantizer | RGBA to ≤ 256-color palette with alpha (tRNS) | k-means in premultiplied Oklab with alpha, optional dithering, libdeflate compression with per-row filter selection | SSIM ≥ 0.97 and size ≤ 45% of lossless libdeflate PNG on the photo fixture |
| PNG lossless optimizer | Re-encode PNG without changing pixels | Bit depth and color type reduction, sampled filter selection and libdeflate; balanced effort for conversion and static RGB8 target compression, bounded stronger fallback on the remaining target paths | Decoded pixels identical; standalone optimization is never larger than the input (otherwise keep input bytes) |
| Matroska and WebM | Demux and mux; video H.264, HEVC, VP8, VP9, AV1; audio AAC, Opus, Vorbis, FLAC, MP3, AC-3, PCM; BlockAdditions for VP9 alpha; Cues and SeekHead | Per the Matroska specification (RFC 9559) and the WebM container guidelines | Round-trip mux and demux preserves packets and timestamps; Chrome-compatible WebM (VP9 + Opus) plays in WKWebView; AVFoundation-independent tests pass |
| AVI | Demux (OpenDML included); mux MJPEG + PCM | Microsoft AVI RIFF specification | Files from common encoders open; MJPEG + PCM output opens in QuickTime-compatible players |
| FLV | Demux; mux H.264 + AAC or 44.1 kHz mono/stereo PCM16 | Adobe FLV specification v10.1 | Round-trip preserves packets and timestamps |
| ICO | Write with PNG-compressed entries 16–256 px; read | Microsoft ICO format | ImageIO reads every entry |
| ICNS | Write with PNG payloads (`ic07`–`ic14`); read | Apple ICNS format | ImageIO and NSImage read every size |
| SVG tracer | Monochrome and up to 8 colors | k-means color layers, marching squares contours, Douglas–Peucker simplification, cubic Bézier fitting (Schneider), stacked filled paths | Re-rasterized intersection-over-union ≥ 0.95 per color layer on the logo fixture |
| Target-size planner | Images, GIF, video, audio | See section 8.10 | Output ≤ target and ≥ 92% of target on the fixtures |

Ogg pages use libogg; the in-house code only arranges packets and granule positions.

## 4. Finder menu

### 4.1 Scope and selection

Finder registration does not grant filesystem access. Folder Access shows
registration separately from read checks; a successful check confirms directory
listing only, not permission for every child or write. Removing an additional
folder removes its explicit registration, not macOS permission or eligibility
under root monitoring. Adding uses NSOpenPanel. Bookmarks refresh on launch,
configuration changes and volume events. Unavailable entries remain removable.

Some iCloud-managed locations suppress Finder Sync menus. The native Finder
Services action **MacEase…** offers the same enabled, applicable
catalog entries and routes them through the normal host validation and job
pipeline. It reads file URLs only; it never authorizes an arbitrary command.
Only Release builds declare the service, so development copies never add a
second, app-name-qualified item.
The setting explains this fallback and links to macOS permission settings.

**Right-click gestures (ADR 0120).** In Finder Windows, bind double right-click
and right-button hold independently to plain (default), Option or Off.
Preserve saved choices on upgrade and when transferring settings.
Only the interactive host may filter matching Finder right-button events.
Resolve the file under the pointer with Accessibility and check the front
window and selection through Finder Automation. Use the selected group when
the target belongs to it. Otherwise use only the identified file. Return
unmatched clicks and early drags to Finder. Keep Control-click available.
On a verified icon or list view background, target the front folder even
when files are selected. On the desktop, read the desktop’s own selected
children through Accessibility and use the Desktop folder for its background.
Require the same permissions and recheck the surface and selection. These
gestures remain independent of Finder Sync in iCloud-managed locations.
If Finder omits a selected URL, give the click back to Finder. Never replay
a lone press once the physical button is up. Check the event source and
modifiers through release and cancel a wheel selection on a mismatch.
Wait 200, 250 (default) or 400 ms after release for a second press. Show
the progress ring while resolving the selection. Use a separate hold time of
300, 400 (default) or 600 ms. Choose a small, standard or large wheel.
Six clockwise positions starting at the top are configurable per file kind
and for mixed selections. Slots can be automatic, empty, a full menu or
a fixed command or preset. Keep unavailable pins empty. The settings
preview never executes a command. Omit Update from gesture menus, hide
Preview from the default wheel and keep HatchZip behind another choice.
Release in the center, an empty slot, a gap or outside to cancel. When an
edge moves the wheel away from the pointer, cross the center first.
Revalidate the hit, window and selection before routing. Reset All restores
plain right-click for both gestures. Diagnostics distinguishes off, missing
permissions, stopped and active monitoring. No selection data enters a
diagnostic report.

**Quick Search and repeat (ADR 0121).** The menu bar reads the front Finder
selection on demand and checks it again before dispatch. Services uses the
pasteboard supplied by macOS. Assign a shortcut through Keyboard Shortcuts
in System Settings. Search the applicable enabled catalog and saved workflows
by title, format, size or keyword. For mixed selections, show how many items
the highlighted operation will use. Up and Down change the current choice,
Return continues and Escape cancels. Confirm HatchZip in search. Supported
recent media and PDF operations and saved workflows can run on a new
selection after review. Retain parameters only for recent committed batches
in the current session. Require all inputs to match and the operation or
workflow to remain available. Do not reuse passwords, input paths or consent.
Search whole displayed numbers in both Quick Search and Settings, including
frame rates, loudness, custom rotation angles and platform sizes. Keep format
names separate from sizes. Capture the command at launch and suppress repeat
when its slot, effective options or relevant output settings change. Unrelated
changes such as an MP3 bitrate edit leave a JPEG conversion available.

**Saved workflows.** A single media export produces a new JPEG, HEIC, WebP,
MP4 or MOV within the requested dimensions and byte budget. Export a new
image even when the source already meets the limits. The organization
workflow reviews destination categories and numbered names for files in
one directory before submitting moves through the normal commit path.
Use normal progress reporting, cancellation and Undo. For custom size
compression, **Preview…** compares an image trial or a video sample of up
to three seconds with the original. Show size and savings and label video
estimates. Sample the beginning sequentially without building a full
video index. Hold the last picture for comparison if audio continues beyond
the video. For FLV with a known duration, defer full stream inspection to
the real operation. Always discard temporary results, including after cancellation.
For still images, the open panel may reuse a quality and scale hint when
reopening the comparison or submitting the batch. Check
the file identity, options and settings and encode again. If the size differs
from the preview or exceeds the target, repeat the regular search (ADR 0127).

- `directoryURLs` includes `/`, home, standard user folders, iCloud Drive and
  its Desktop/Documents locations, every mounted volume root, and explicitly
  added folders. Host-owned bookmarks resolve folder moves without mounting
  unavailable volumes. The resolved paths are an optional menu-file field;
  absent fields decode as empty. Notifications only trigger a reread. Workspace mount,
  unmount and rename notifications refresh registration outside menu handlers
  (ADR 0033). Local, separate-volume and network paths require release checks.
- Item menus use `contextualMenuForItems`. Folder-background menus use
  `contextualMenuForContainer` and the targeted folder's operations.
- `menu(for:)` returns within 30 ms for 1,000 selected items. Classification and
  pruning use filenames, extensions, and per-kind counts only. The extension
  never reads selection contents, sizes, HDR metadata, or animation frames.
  The host checks real content types and skips mismatches with a reason.
- Size-aware compression pruning, Finder icon progress, and nested SF Symbols
  require successful platform spikes before adoption. Until then, size presets
  remain visible and the host reports files already below the target. No
  synchronous GIF probing or persistent progress badges are used.

### 4.2 Structure and pruning

One top-level **MacEase ▸** uses the extension's Context Page template glyph
(ADR 0027). The user arranges every menu scope in Settings > Finder Menu
(section 7); the defaults follow section 4.4 (ADR 0079). Each scope (Commands,
then each kind including All Files) has the sections **MacEase Menu**, **More** and
**Hidden**; Commands also has **Finder Menu**, whose groups appear directly in
Finder's context menu outside MacEase. Within a section, groups keep the order
the user chose. Hidden groups are not published.

Inside MacEase, the Commands groups placed in MacEase Menu come first (section
4.5), followed by one separator. A single kind then exposes the groups of its
MacEase Menu section directly. All Files groups placed in MacEase Menu follow
behind a separator. A final separator and **More ▸** (Japanese: **その他**) hold
the More sections of the selected kinds, then the More section of Commands,
separated from each other. Empty More menus disappear. Mixed selections retain
`MacEase ▸ Kind (n) ▸ Operation ▸ Choice` for MacEase Menu groups, with All
Files groups inline after the kind submenus. Their single final More menu uses
`Kind (n): Operation ▸ Choice`, without another kind submenu, keeping every
path within four levels. Counts and single-selection limits use that kind's
subset. Unknown files and packages receive All Files operations. Folder
selection never enables recursive media operations. The folder-background
**yt-dlp…** item is a Commands group placed in Finder Menu by default.

When the host is available and knows a newer release, the default Commands
arrangement shows **Update Available (v3.1.0)** (Japanese:
**アップデートがあります（v3.1.0）**) first inside MacEase. The version is
dynamic. Its cached, non-template SF Symbol uses system blue; Finder Sync does
not preserve attributed title colors. It opens the authenticated Update route,
independently of the selection. Unavailable hosts never show this item.

**Show Finder Preview** (Japanese: **Finderプレビューを表示**) follows Update by
default. While the saved Finder Preview setting is on, the host rewrites
menu.json so the item reads **Hide Finder Preview** (Japanese:
**Finderプレビューを閉じる**); Finder Sync does not reliably show checkmarks, so
the title states the action. The item is available for every selection,
including unknown types and folder backgrounds, whenever the menu advertises it
and the host is available.

Positions never adapt to usage. Pruning a group for the current selection never
promotes another group from More. Shared Rotate/Flip and Convert/SDR/animation
groups move together; JSON commands have individual groups. A group shown in
Finder Menu, MacEase Menu or More always keeps at least one visible leaf: when
the last checked leaf of a group is unchecked by any path, or when turning off
the extra angle removes Rotate's only checked leaf, the group moves to Hidden in
every affected scope and its new-install leaves are restored. The same rule
runs at launch. Cluster separators between operations are kept while a section
retains its default order and dropped once the user reorders it. Reset All
clears the arrangement.

Only image/video Resize and image/video/audio Compress have **Custom Size…**,
and video Playback Speed has **Custom Speed…**.
Flip leaves share Rotate. Video animation leaves share Convert. JSON commands
are flat operation-level leaves. Separators divide preset groups.
There are no category headers inside homogeneous menus, redundant option forms,
or fifth-level submenus. Format leaves use plain names such as **PNG**.
Ellipses indicate input, review, or confirmation, not immediate processing.

Selection rules:

- Canonical aliases include jpg/jpeg/jpe, tif/tiff, heic/heif/hif, aif/aiff,
  and ogg/oga. A conversion target is hidden only when it is a no-op for every
  selected file of that kind. A mixed-format selection can still normalize to
  one format. Audio M4A AAC and ALAC leaves are never pruned by extension,
  because the codec is unknown without reading the file.
- Text structural conversion requires one canonical source format and offers
  only its valid targets. Generic text formats can still derive TXT. JSON
  Pretty Print, Minify, and Sort Keys appear only when all Text inputs are JSON.
- Audio Trim, Choose Frame, and Extract Pages require exactly one input of that kind. PDF Merge requires two or more PDFs.
  Make PDF supports one image directly and opens page ordering for two or more.
- Analyze combines all selected folder roots in one report. It has no
  single-folder limit. Repeated and overlapping roots are counted once.
- Hidden operations and individual leaves are removed before serialization.
  Empty submenus and redundant separators disappear after selection pruning.
  The host validates count, type, capability, and parameters again on invocation.
- Apple Intelligence items require availability and the saved AI toggle.

### 4.3 Classification

| Kind | Extensions |
| --- | --- |
| image | jpg, jpeg, jpe, png, apng, heic, heics, heif, hif, avif, jxl, webp, gif, tif, tiff, bmp, tga, psd, ico, icns, svg, dng, cr2, cr3, nef, arw, raf, orf, rw2 |
| video | mp4, m4v, mov, mkv, webm, avi, flv; plus fallback-decoded inputs wmv, asf, mpg, mpeg, m2ts, mts, vob, rm, rmvb, 3gp, 3g2, mxf, dv, ogv (section 25.3) |
| audio | mp3, m4a, aac, wav, aif, aiff, aifc, flac, ogg, oga, opus, caf; plus fallback-decoded inputs wma, ac3, dts, mp2, wv, ape, tta, amr, ra, mka (section 25.3) |
| pdf | pdf |
| document | docx, pptx, xlsx, odt, rtf, rtfd (including directory packages) |
| plist | plist (binary or XML) |
| text | txt, text, md, markdown, log, csv, tsv, ini, cfg, conf, json, xml, yaml, yml, toml, html, htm, css, js, mjs, cjs, ts, tsx, jsx, c, h, cpp, hpp, cc, hh, cs, java, kt, py, rb, go, rs, php, pl, lua, sh, bash, bat, cmd, ps1, psm1, sql, srt, vtt, asc, tex, rst, env, props, properties, gradle, cmake, m, mm, swift, vb, r, jl |
| archive | zip, 7z, tar, gz, tgz, bz2, xz, rar, including compound `tar.gz` names and `.zip.NNN`, `.7z.NNN`, `.tar.gz.NNN` split volumes (section 8.5) |
| folder | Directories. Packages such as `.app` are files with only All Files operations. |

M4A remains Audio. Flect's classification of M4A as Video is not adopted.
Scripts and source files are decoded as text and never executed.

### 4.4 Menu groups and defaults

The first table gives the default MacEase Menu order and default More groups
of each kind; the user can rearrange them (section 4.2). The Commands scope
defaults are in section 4.5. Semicolons separate visible groups. The second
table lists preset groups; semicolons there render as separators. `hidden` means hidden only on new
installs. Single leaves and count constraints follow section 4.2.

| Kind | Primary groups, in order | More groups |
| --- | --- | --- |
| Images | Edit Photo…; Convert; Compress; Resolution; Rotate; Background; Recognize Text | Upscale Photo…; Add Backdrop; Make PDF; Make GIF; Join Images; Extract Frames; Trim Borders; Remove Metadata; Rename with Apple Intelligence… |
| Videos | Edit Video…; Convert; Compress; Resolution; Extract Audio; Thumbnail; Subtitles | Rotate; Playback Speed; Remove Audio; Frame Rate; Background; Extract Frames |
| Audio | Trim…; Enhance Audio…; Convert; Compress; Normalize Loudness; Subtitles | — |
| PDFs | Edit Pages…; Merge…; Export as Images; Export as Text; Compress; Rotate; Extract Pages…; Split into Pages | Rename with Apple Intelligence…; Add or Remove Password…; Watermark…; Page Numbers |
| Documents / Property Lists | Convert | — |
| Text | Convert; Pretty Print; Minify; Sort Keys | Encoding; Line Endings; Lines; Compare |
| Folders | Compress; Rename…; Organize…; Analyze…; Remove Duplicates…; Remove Empty Folders… | Folder Tree; Rename Contents with Apple Intelligence… |
| Archives | Extract with HatchZip; Extract RAR; Browse Contents… | — |
| All Files | — | Share with QR Code…; Find Related Files…; Encrypt or Decrypt…; Checksum; Base64 |

Remove Duplicates omits its ellipsis under an automatic keep policy.
Every operation absent from the primary table defaults to More, in catalog
order. All Files groups default to More. Groups added by a later version are
appended to More in scopes the user has customized.
The arrangement is stored in UserDefaults under `menu.arrangement` as
`{"version": 1, "scopes": {scope: {section: [groupID]}}}`, holding only
customized scopes; a scope equal to its defaults is not stored. Group IDs, never
localized paths, identify groups. Unreadable arrangement data is copied to
`menu.arrangement.unreadable`, logged, and replaced by the defaults. On the
first launch with this model, the legacy `menuPlacements` choices and groups
whose leaves were all hidden migrate once into the arrangement, which
reproduces the previous menu; the folded groups' leaf keys leave the hidden
list except for new-install defaults, and `menuPlacements` is deleted and never
written again. A later launch never migrates again. Layout partitions indexed
entries once and preserves original request indices. Removed operation
visibility keys are discarded; a hidden `video.trim/` migrates once to
`video.edit/`.

New installations and Restore Defaults hide AI Rename and Organize. Preserve
existing menu choices. Within More, group Base64, checksums and text encoding
under Developer. Users can still promote or hide them individually. Secondary
conversion formats appear in a nested More menu when other formats apply.

| Submenu | Groups in display order |
| --- | --- |
| Image Resize | 75%, 50%, 25%; Long Edge 3840 px (hidden), 2560 px (hidden), 1920 px, 1080 px, 720 px, 480 px, 360 px; Custom Size… |
| Image Compress | Discord (20 MB), X (5 MB), Instagram (8 MB), Email (18 MB), Web; High Quality, Medium Quality, Low Quality; Custom Size… |
| Image Convert | PNG, JPEG, HEIC, WebP, AVIF, JPEG XL (More); GIF, TIFF (More), BMP (More), TGA (More); ICO (More), ICNS (More), SVG, PDF; SDR when applicable (section 8.12) |
| Image and video Rotate | 90° Right, 90° Left, 180°, 45° (hidden, editable extra-angle slot); Flip Horizontal, Flip Vertical |
| Background | Remove, Green Screen, Blue Screen, Custom Color, Blur; Color Key for images only |
| Add Backdrop | Light, Dark, Blue Gray, Sand |
| Remove Metadata / Recognize Text | All, Location Only, Selected Fields / Copy Text, Save as .txt, Show |
| Make GIF / Join Images | 10 fps, 5 fps, 1 fps / Vertical, Horizontal, Grid |
| Video Resize | 50%; 2160p (4K) (hidden), 1080p, 720p, 480p, 360p; Custom Size… |
| Video Playback Speed | 0.5×, 0.75×, 1.25×, 1.5×, 2×, 4×; Custom Speed… |
| Video Thumbnail | First Frame, Middle Frame; Choose Frame… |
| Video Extract Frames | Every Second, Every 5 Seconds, Every 10 Seconds |
| Audio and video Subtitles | SRT, WebVTT, Plain Text; Translated SRT |
| Video Compress | Discord (20 MB), X, Instagram Reels, LINE, Email (18 MB); 10 MB, 25 MB, 50 MB, 100 MB (hidden); High Quality, Medium Quality, Low Quality; Custom Size… |
| Video Convert | MP4, MOV, M4V (More), MKV, WebM, AVI (More), FLV (More); GIF, GIF for X (15 MB), Animated WebP, APNG (More); SDR when applicable |
| Extract Audio | Original (first), M4A (AAC), M4A (ALAC), MP3, AAC, WAV, AIFF (More), FLAC, OGG (Vorbis) (More), Opus (More) |
| Audio Convert | MP3, M4A (AAC), M4A (ALAC), AAC, WAV, AIFF (More), FLAC, OGG (Vorbis) (More), Opus (More), CAF (PCM) (More), CAF (ALAC) (More) |
| Audio Compress | 192 kbps, 128 kbps, 96 kbps, 64 kbps; Custom Size… |
| Normalize Loudness / Frame Rate | −14 LUFS, −16 LUFS, −23 LUFS / 24 fps, 30 fps, 60 fps |
| PDF Export as Images / Rotate / Page Numbers | PNG, JPEG, TIFF / 90° Right, 90° Left, 180° / Bottom Center, Bottom Right |
| Encoding / Line Endings / Lines | UTF-8, UTF-8 with BOM, UTF-16, Shift_JIS / LF (macOS, Linux), CRLF (Windows) / Sort, Remove Duplicates, Remove Empty Lines, Trim Trailing Whitespace |
| Folder Compress / Folder Tree | ZIP, 7z, TAR, tar.gz / Copy, Save as .txt, Save as .md |
| Checksum | SHA-256, MD5, SHA-1 (hidden), SHA-512 (hidden) |
| Base64 | Encode, Decode |

Platform size labels are generated from saved preset limits, never hardcoded
beside editable values. General percentage, pixel, angle, byte-target,
frame-rate and loudness slots are edited in the Options… sheets of Finder Menu
(section 7). Text conversion pairs are specified in section 8.13.

### 4.5 Finder commands

The Commands scope holds host commands that act on the Finder selection without
an operation entry. Its default arrangement places, in this order, Update
Available, Finder Preview, New File, Copy Path and Open Terminal Here in
MacEase Menu, and yt-dlp… in Finder Menu. The user can reorder them, move them
to Finder Menu or More, or hide them (section 4.2). Each command appears only
for the selections listed below and runs through the request route of section
3.3 (ADRs 0080 and 0087).

| Command | Offered for | Behavior |
| --- | --- | --- |
| **New File ▸** Text, Markdown, Rich Text, Word | A folder background, or one selected folder that is not a package | Runs `folder.newFile` (section 3.5) through JobCenter with Activity, history and Undo, then selects the new file in Finder |
| **Copy Path** | Any selection, or the folder of a background click | Copies space-separated paths quoted for a POSIX shell |
| **Open Terminal Here** | One selected item, or a folder background | Opens Terminal in the folder, or in the parent of a file or package |

New File lists the templates enabled in `finderCommands.newFileTemplates`;
all four are enabled by default, and with none enabled the command is omitted.
Template names use the localized **Untitled** (Japanese: **名称未設定**).

Copy Path leaves a path unquoted when it contains only ASCII
letters, digits, `/`, `.`, `_` and `-`; otherwise it single-quotes the path and
escapes embedded single quotes (`'\''`). Multiple items are joined by single
spaces and no preset parameter is accepted. A pasteboard write failure is reported.

Open Terminal Here opens the folder with
`NSWorkspace.open(_:withApplicationAt:configuration:)` and the application at
`finderCommands.terminalApplication`, which defaults to
`/System/Applications/Utilities/Terminal.app`; an empty or relative saved value
uses that default. It sends no Apple events. A missing application or an open
failure is shown in the failure panel even when notifications are off.
Reset All Settings restores both command settings.

## 5. Panels

Windows appear for essential per-run input, destructive review, results, and
explicitly requested Finder Preview (section 25.1).
They use native title bars, system controls, grouped forms, and system colors.
Flect supplies interaction structure. Finder copy windows and macOS Settings
supply layout conventions. Reserve glass for the floating markup palette
(section 8.1.2) and the collapsed preview tab (section 25.1). Avoid
decorative cards, gradients and repeated labels, consistent with the
[Impeccable slop catalog](https://impeccable.style/slop/) and
[Apple menu guidance](https://developer.apple.com/design/human-interface-guidelines/menus).

Finder Sync opens run and command URLs without activating the host, except
for explicit Open, Update and yt-dlp actions. Bring a requested input window above
Finder even while activation is pending. Ignore earlier click notifications.
Opening or switching to Finder brings visible, normal-level MacEase windows
to the active Space. If a MacEase companion had keyboard focus when the
user switched to another app, restore focus to that window on the next
return to Finder. Preserve its first responder. Skip closed, minimized or
hidden windows and windows with an attached sheet. Otherwise Finder
keeps keyboard focus. Exclude Activity and Diagnostics & Logs.
Preserve stacking order if Finder finishes activation
late or reports a new front window during activation. Keep the original
settling deadline when following that change. Ignore stale focus
notifications (ADR 0124). A direct click from MacEase into Finder leaves the
clicked window above them. A right-click or Control-click suppresses this
ordering and returns focus to Finder only when the
window under the pointer belongs to Finder and is on the normal layer.
An ordinary click there also releases a key nonactivating panel. Only an
interactive host monitors clicks. The focus monitor stays `.listenOnly`.
Section 4.1 defines the only opt-in exception for filtering and replay.
Check the window number captured with the click. Only a synchronous event
that identifies Finder as its target can use a coordinate lookup instead.
Count editors across all hosts through completion of close cleanup before
returning to accessory mode (ADR 0117).

Input panels center on the active screen, accept Return for the action and Esc
for Cancel, and focus the first field. The photo and video editor keeps Esc
for its tools and asks before closing with unsaved edits (section 8.1.1). They validate inline and disable invalid
actions. Forms are about 420 pt wide, media panels 600 pt, with content-driven
heights that support larger text. Keyboard controls provide alternatives
to dragging. Reduce Motion, Reduce Transparency, and Increase Contrast use
system behavior. Remember values for retained panels and the download choices in section 22.1.

| Panel | Used by | Contents |
| --- | --- | --- |
| Size | Image/video Resize > Custom Size… | Width and Height in pixels, live result for the first file. One blank dimension preserves proportions; both fit inside the box. Images have Allow enlarging. No mode picker. |
| Target size | Image/video/audio Compress > Custom Size… | One decimal size field, largest-selected-file hint and live byte equivalent. Image requests expose Allow downscaling; other processing options remain in Settings. No quality/platform picker. |
| Photo / video editor | Images or videos; over-limit LINE clips with a preselected range | Resizable dark workspace: unified toolbar with centred tool tabs, large viewer with centred transport, sectioned right inspector; video timeline below. Sections 8.1.1–8.1.2. |
| Speed | One or more videos, Custom Speed… | Numeric playback speed, presets, current save policy. |
| Trim | Audio trim | Resizable dark window with a full-width waveform timeline, centred transport and Start/End/Length timecodes (section 23.2). |
| Frame picker | Single video Choose Frame… | Preview and timestamp. |
| PDF page editor | Single PDF Edit Pages… | Page grid, native preview, ordered selection, reorder/delete and session Undo/Redo (section 20.2). |
| Page order / Page select | PDF Merge, Make PDF with multiple images / Single PDF Extract Pages… | Thumbnails, reorder/remove, Move Up and Move Down / Page ranges and thumbnails. |
| PDF password / Watermark | Single PDF Add or Remove Password… / PDF Watermark… | Current/new password with confirmation and RC4 disclosure / One-line diagonal text input (section 8.6). |
| Rename / AI rename | Rename requests | Edit Name rules or numeric and alphabetic sequences, filters, sorting, preview and conflict counts (section 8.4). AI suggestions remain editable and require confirmation. |
| Organize | Folder Organize… | Proposed categories, custom instructions, file-move preview and optional background watching toggle (section 20.1). |
| Duplicates | Ask every time, the default keep policy | Opens after the scan finishes in Activity. Verified groups with keep-one choices, oldest/newest proposals, reclaimable bytes, Move to Trash. Permanent deletion requires an additional alert. |
| Analyze | Selected folder roots | Opens after the scan finishes in Activity. One combined report, named roots, totals, largest 50 files, size by type, duplicate and empty summaries, and Export… with a format pop-up (CSV, JSON, HTML, Plain Text, Markdown) that starts at the Settings default. |
| Browse Contents | Single ZIP Browse Contents… | Searchable hierarchy, read-only member preview and selective export (section 8.14). |
| Media download | Folder or background yt-dlp… | Multiple links, Analyze, Video / Audio Only / Images, editable names, format, resolution, subtitles, destination and per-item progress and retry (sections 22.1 and 24.1). |
| Upscale / Enhance Audio | Single image Upscale Photo… / Single audio Enhance Audio… | Input dimensions/limits and local Swin2SR confirmation / Clean Speech vs Vocals & Instrumental mode and downmix disclosure (section 24.3). |
| Local share / File protection / Related files | Share with QR Code… / Encrypt or Decrypt… / Find Related Files… | Private-LAN interface picker, QR code, 15-minute timer and Stop Sharing / Passphrase entry & confirmation / Folder scope picker, exact and similar-image matches with Reveal in Finder (sections 24.2 and 24.4). |
| Update | Update Available / menu bar / notification | Available vs installed version, manual upgrade steps, Open Extension Settings and Download from Official Site (section 12). |
| Text result | OCR Show, multi-file checksum, report details | Read-only text, Copy and Save. |
| Password / Encoding | Engine requests | Secure archive password field remembered only for the batch, or ambiguous source text encoding. |
| Panel failure | Failed panel preparation | Actionable failure and retry or close. |

Angle, Animation, Background, Subtitles, Extract Audio, and generic Options
panels are removed. Their values move to Settings as listed in section 7.
The Empty Folders checklist is replaced by a confirmation alert after scanning
in Activity. It lists at most 12 paths and the remaining count, with Move to
Trash and Cancel. Permanent deletion uses Delete Permanently and defaults to
Cancel. No excluded or unreadable descendant can make a parent deletable.

## 6. Progress and feedback

One shared **Activity** panel opens automatically only for failures (including
partial and history failures) and decisions that need an answer. It appears
immediately without taking focus from Finder. **Show Activity** in the menu
bar or Window menu also shows running work, including scans for duplicates,
empty folders and Analyze. The closable, nonactivating panel remembers its
frame. There is no timer or preference for automatic display or dismissal
(ADR 0117).

Each batch row shows operation and count, current filename, completed/total,
a determinate progress bar or indeterminate scan, and a separately labelled
Stop button. Rows use spacing rather than cards. Status is **Done.**,
**Finished with {n} problems.**, **Finished — {n} skipped.**,
**Finished with {n} problems, {m} skipped.**, **Cancelled.**, or **Failed.**
Skipped items and warnings on successful items are not problems. Successful
results use a success symbol and normal text color even when notes are present.
Warnings appear as secondary notes behind a compact **1 note** / **{n} notes**
disclosure with an info.circle symbol (Japanese: **メモ {n} 件**). Repeated notes
appear once with the affected file count; the disclosure count sums distinct
notes per file. File Results and Show All retain individual file notes.
Failures use xmark.octagon.fill and the error color; skips stay neutral.
Failure headlines name the action, file, cause and next step. Associated decode,
encode, commit, unexpected-error, unsupported-codec and malformed-input
diagnostics appear as
selectable text in a collapsed **Details** disclosure (Japanese: **詳細**).
After five problems, **More Results** reveals the remaining rows and their
diagnostics, including batches without a comparison or retry session.
Show the cause of a failed rename before the other entries it stopped.
Scan rows read **Scanning {folders}…** with an indeterminate bar until the
scan reports progress; Stop cancels the scan and opens nothing. Finished rows
offer Show in Finder and Undo when applicable.

A file that stopped because it holds content the output cannot carry over
(section 8.2) is a question, not a failure. Its status line reads **1 file
needs your confirmation.** / **{n} files need your confirmation.** with an
accent question-mark symbol and primary text; when real problems are present,
both status lines show, and VoiceOver reads both. One grouped box below the
problem list names the content: one statement for a single file, or an
introduction and every affected file with its kinds, without a cap. A plain
sentence per kind says what leaving it out means, then a sentence says what
happens to the originals: in Replace mode the files are replaced and the
originals move to the Trash with Undo; otherwise new files are made and the
originals stay. Nothing is collapsed. The button names up to two kinds
(**Continue Without Timecode**, **Continue Without Subtitles and Timecode**) and
reads **Continue Without Them** for three or more. It resubmits only the
affected files, and each file's consent covers only the kinds reported for that
file and the file version that was inspected. The answer applies once.
Retry or continuation creates a new batch. Remove resolved entries from the
earlier result and dismiss it once no problems or questions remain.
Match download retries to their original batch and selection even if the
retry finishes first. A new save from the same photo, video or trim editor
supersedes failures for the inputs it retries. Password, encoding and video trim prompts take over
their respective items without leaving a second failure in Activity.
**Retry Failed…** excludes files awaiting a decision. Closing the window
leaves questions pending and writes nothing on the user's behalf.

Remove successful rows immediately, including those with notes. Skipped
and cancelled items alone do not keep a batch visible. Hide the panel when
no visible rows or paused extractions remain. **Stop** cancels the chosen
batch. Closing the window leaves running jobs alone.

The menu bar keeps active batches, Cancel, Results, and the last 10 batches
with Undo and Show in Finder. General > Menu Bar has **Show in menu bar** (on)
and **Show recent operations** (on). Turning Show in menu bar off removes the
status item at once; turning it on restores it (ADR 0081). Notifications and
Activity keep working while it is hidden, and opening MacEase again (from Finder, the
Applications folder or `macease://open`) opens Settings, or Welcome until setup
is done. Show recent operations hides only the Recent block and is disabled
while the status item is hidden. The update item, Turn On Finder Extension,
Show Activity, In Progress with Cancel and Pause, Results, **Pick Color from
Screen**, **Finder Preview**, Settings…, Check for Updates and Quit MacEase are
not optional. Pick Color from Screen shows the system magnifier
(`NSColorSampler`, which needs no Screen Recording permission), copies the
picked colour as `#RRGGBB` at once and announces it to VoiceOver. Every copy,
the pick and each Copy as item, also posts the app's usual notification banner
"Copied as HEX" (or RGB, HSL) with the copied text as its body, when
notifications are on (ADR 0106). Until quit, a
**Last Color** row with a swatch then offers Copy as HEX, Copy as RGB
(`rgb(r, g, b)`) and Copy as HSL (`hsl(h, s%, l%)`); wide-gamut picks clamp into
sRGB and nothing is saved. With the status item hidden the command is
unavailable; the editor's eyedropper, colour well and the system colour
panel's eyedropper remain. **Finder Preview** shows a checkmark while the
saved setting is on. Choose it to bring Finder back and expand the preview.
When Finder and the open pane are already in front, choosing it turns the
setting off. The same applies to a focused permission window. **Show Activity** is
available for running jobs, paused extractions and retained sessions. The
status item uses the Context Page template glyph (ADR 0027). While busy, its
highlighted row steps through three frames every 0.4 s; with Reduce Motion on,
a static busy frame shows instead. An attention badge appears when the latest
batch has failures other than cancellation, or when Finder Sync is disabled
after onboarding. Opening the menu or a later successful batch clears it.
The status item retains the native labels **MacEase**, **MacEase, processing**,
**MacEase, needs attention**, and **MacEase, update available**.

`UserNotifications` sends at most one completion banner per batch, with counts,
the first problem, Undo, and Show in Finder. Fully successful batches show only
the completion summary and a note count when needed, never note text. Raw engine
diagnostics stay out of notification bodies. A retained, visible result
suppresses its duplicate banner. Immediately dismissed successes remain
eligible for notifications. Cancellation alone sends no banner. If Undo
fails, report the affected file and keep the failed entries available to retry.
**Show in Finder** reveals outputs without first
activating MacEase. Stale-menu and permission notifications remain actionable.

### 6.1 Dismissing results and update attention

Keep up to 20 completed results without pending decisions. Resolve the
previous result before applying the limit to a failed retry. Dismissing a
result or closing Activity clears completed failures, their transient
comparison and retry data, and matching notifications. Closing the window
preserves only unanswered questions from a mixed result. Notification Center dismissal clears the
matching completed Activity row.
Running jobs can be shown again; paused extraction recovery, durable history,
and Undo remain available. Automatically closed results do not reappear. The
menu bar marks an available update with an attention glyph and update-specific
accessibility label, and places its Update window action first. Opening the menu
does not clear update availability.

Invalid inputs become per-item skipped or failed results while valid items
continue. Per-file problems never open modal alerts. Panels validate inline.
Alerts remain for blocking app states, failed history flush on quit,
Remove Empty confirmation, and permanent-delete confirmation.

## 7. Settings

Settings uses a resizable `NavigationSplitView` sidebar and grouped detail forms,
with a minimum size of 720 × 520 pt. The sidebar lists pages in four unlabeled
groups separated by spacing: General, Finder Menu, Finder Windows, Folder
Access; Images, Video, Audio, Text & PDF, Folders, Text Recognition & AI;
Organization, Workflows; Advanced, About. Search filters the sidebar by title, topic or menu entry. Changes apply immediately and persist in
host `UserDefaults`, except preset overrides in section 9. There are no Apply
or OK buttons. Language changes ask before relaunch because active jobs stop.

| Page | Settings and defaults |
| --- | --- |
| General | Language (System, English, Japanese, Simplified Chinese, Korean), Open at login (on), notifications, Check for updates automatically (on). Saving Results: Save results — Save as new file (default) / Replace original (move original to Trash, Undo); If some content can’t be kept — Ask (default) / Save without it (applies only to results saved as new files; Replace always asks; section 8.2). Menu Bar: Show in menu bar (on), Show recent operations (on, disabled while the status item is hidden). Allow permanent deletion (off). Show Welcome Window… |
| Finder Menu | One organizer per scope, chosen with **Menu for** (Commands, then each kind and All Files). One list shows MacEase Menu, More and Hidden, plus Finder Menu for Commands, with drag reordering within and across sections and multiple selection, Move Up / Move Down (Option-Command-Up/Down), Move To, a context menu, expandable leaf checkboxes with "n of m items", capability and fixed-item notes, VoiceOver position values, and per-scope Restore Defaults… with confirmation. The last checked leaf of a group cannot be unchecked ("Hide it instead to remove it from the menu."). Options… sheets hold Images/Videos Resolution slots, Videos Compress MB slots and platform presets, Images Compress platform presets, Images/Videos Rotate extra angle (45°), Videos Frame Rate values and Audio Normalize Loudness values, each with one Reset for the sheet. In Commands, Open Terminal Here ▸ Options… chooses the app (Terminal by default; iTerm, Ghostty, Warp, WezTerm and kitty when installed, found by bundle identifier without launching them; Other… opens an application panel); a saved app that no longer exists shows "“name” can’t be found. Choose another application." New File ▸ Options… has Text, Markdown, Rich Text and Word template checkboxes, all on; with none checked New File is left out of menu.json and its row reads "No templates selected". |
| Finder Windows | Double right-click and hold (both on), individual timing and a configurable radial menu with an interactive preview (section 4.1). Finder Preview: Show Finder Preview (off), with a hint about side placement and dragging the outer edge. Storage Bar: Show storage bar in Finder windows (on), including capacity, selection count and combined file size when available, with the hint "To see it, choose View > Show Status Bar in Finder." while Finder's status bar is hidden. Permissions: Accessibility and Automation status, read without prompting, with Open Settings… when not allowed. Folder Backgrounds (no image or folders by default): Choose Image…, Crop image to (Full screen default, or Front Finder window), Frosted glass effect (off), Add Folders…, per-folder Open in Finder and Remove, Remove Image and Backgrounds (section 25.4). File Types: Source code and text, HTML, Markdown, SVG, PDF, Fonts, Images, Video, Audio, Archives (all on; off uses the macOS preview). Text: code font (System Monospaced or an installed monospaced family), code font size (12, 9–24), wrap long lines (on). Fonts: sample text (empty uses the built-in sample). Trusted Folders: Add Folder… and Remove. Section 25. |
| Folder Access | Locations: standard and additional folders with access-check status, Add Folder…, Remove from List, Check Access, Show in Finder. Access and Availability: Extension Settings…, Files & Folders…, Full Disk Access…, Refresh. |
| Images | Default Quality per format, Optimize PNG files when converting, Target-Size Compression (Allow lower resolution, Allow lower frame rate), GIF dithering, Remove Metadata fields (EXIF, GPS, maker notes, comments, XMP, IPTC), Background: Subject to keep (Subject default, or Person), Green Screen color (#00B140), Blue Screen color (#0047BB), Custom Color and blur radius, Color key and its tolerance, Corner color for rotation (transparent when possible or a chosen color), SVG Method (Trace shapes or Embed PNG) and Colors (1–8). |
| Video | Codec for re-encoding (Auto, H.264, HEVC), Priority (speed or quality), Allow lower resolution and Allow lower frame rate, Corner color, editable frame-rate values, animated-image width/fps/colors/dithering/loop/range defaults for GIF/WebP/APNG, thumbnail format/quality/maximum width, Subject to keep (Person default), transparent-video format. Frame-rate menu values are in Finder Menu > Videos > Frame Rate > Options…. |
| Audio | Default Bitrate per format, MP3 mode (CBR/VBR) and VBR quality, extracted-audio bitrate (Automatic (keep original when possible) copies the stream, explicit rates apply to lossy output only). Loudness menu values are in Finder Menu > Audio > Normalize Loudness > Options…. |
| Text & PDF | Characters Shift_JIS cannot encode (fail default, ?, numeric references, or validated custom substitute), JSON indent (2, 4, tab), Sort keys comparison (ordinal default, case-insensitive, natural), ascending/descending (ascending), recursive/root-only (recursive), Keys to put first (empty), primitive-array sorting (off), CSV type inference (off). PDF section: page image resolution (144 dpi), layout (pages folder default, loose files optional). |
| Folders | Verified duplicate matching, minimum bytes (0), ignore empty files (on), optional name/time match (off), Ignore hidden files, copy to keep (Ask every time default, Keep oldest, Keep newest), excluded folder names plus an Exclusion Rules sheet for folder, file, and extension patterns per scope (all folder scans, Remove Duplicates, Remove Empty Folders, Folder Tree, Analyze, Rename), folders-only Tree (off), empty-folder definition, rename defaults, archive defaults including exclusion of `.DS_Store`, `__MACOSX`, and AppleDouble files from new archives, Analyze default export format (CSV). |
| Text Recognition & AI | OCR languages and output default (clipboard), OCR file encoding (UTF-8 default, UTF-8 BOM, UTF-16 LE BOM, Shift_JIS), spoken language, subtitle format and translation target, Use Apple Intelligence. Audio and video share subtitle settings. |
| Organization | Approved folder policies, category and instruction editor, per-folder background watching and pause/resume controls, Recent Organization list with old-name search, category correction and batch Undo (section 20.1). |
| Workflows | Add, edit and delete named media exports or type-based numbering workflows. No default workflows. |
| Advanced | Export and import portable settings, workflows and edited presets after validation. Apply the editor’s label and image-format checks before importing anything. Identify an invalid local preset on export. Exclude tokens, access permissions, monitored folders, history, output mode and deletion policy. Concurrency, Security: Create New Token, History: Clear History…, Reset All Settings… with confirmation, Troubleshooting: Open Diagnostics & Logs, Report Issue…, Open Console, Copy Diagnostics. Full Disk Access stays on Folder Access. Reset preserves history and preset overrides unless explicitly selected. |
| About | Version, links, MIT license, third-party notices. |

Open **Matching** to change duplicate matching filters. Open **More Sort
Options** to pin keys or sort arrays of primitive values. Numeric menu values keep invalid text visible beside an inline
message and never save it.

Per-preset visibility uses stable operation/preset IDs and preserves hidden
operation choices during migration. Default-hidden leaves in section 4.4 apply
only to new installs. Existing installs retain their menu visibility, including
when they never customized it. New visibility defaults never overwrite a user's
choices. Unsupported capabilities remain unavailable regardless of visibility.
Saved changes rewrite menu schema 4 and its catalog hash. Per-scope Restore
Defaults… returns that scope's order, sections and leaf checkboxes to the
new-install defaults and keeps Options… values. Reset All stores an empty
arrangement. Moving a group out of Hidden whose leaves are all unchecked
restores its new-install leaves. Options sheets keep Reset enabled while a
field shows a rejected value and clear it on Reset.

No removed panel retains an exclusive value. Image/video fill, masks, background
colors and format, animation options, subtitle languages, extracted-audio bitrate,
convert quality, SVG colors, PDF dpi/layout, custom frame rate, custom loudness,
and metadata fields are reachable in their Settings pages and used by planners.
The arbitrary-angle dial is replaced by one editable extra-angle leaf.

## 8. Operations

Columns: **ID** is the stable operation identifier. **Mode** is the commit mode
from section 3.5. Transform resolves through the output-mode switch. Presets
are menu leaves with groups and visibility from section 4. Only Resize and
Compress offer Custom Size…, and video Playback Speed offers Custom Speed…. Essential input windows are listed in section 5.

### 8.1 Images

Inputs: everything ImageIO decodes (including HEIC, AVIF, JXL, WebP, RAW and
DNG), plus SVG rendered by WKWebView with a content rule list that blocks every
network load, plus ICO and ICNS via the in-house readers when ImageIO fails.

| ID | Presets | Mode | Behavior and acceptance |
| --- | --- | --- | --- |
| `image.edit` | — (editor) | Transform | One or more decoded still images: geometry, color, styles, automatic correction, markup, comparison and session Undo. HDR color/markup edits and RAW outputs always keep the original. Sections 8.1.1–8.1.2 and 20.2. |
| `image.enhance` | — (panel) | Derived | Local Swin2SR Core ML 2× upscaling for one opaque, 8-bit SDR still up to 1,000,000 pixels; writes `<stem>-2x.png`. Section 24.3. |
| `image.resize` | 25%, 50%, 75%, long edge 360, 480, 720, 1080, 1920, 2560, 3840 | Transform | Lanczos via Core Image; keeps format and every animation frame; never upscales unless Allow enlarging is enabled in the Size panel or saved resize settings |
| `image.compress` | Discord, X, Instagram, Email, Web, High, Medium, Low quality | Transform | Size targets per section 8.10; quality presets map to per-format quality values; PNG uses lossy quantization; keeps format unless the preset requires another (Instagram requires JPEG) |
| `image.convert` | PNG, JPEG, HEIC, WebP, AVIF, JPEG XL, GIF, TIFF, BMP, TGA, ICO, ICNS, SVG, PDF | Transform (always Derived for RAW/DNG/PSD inputs and PDF output) | Animated inputs retain all frames and timing in GIF, APNG, or animated WebP; incompatible targets fail before writing. Multi-page TIFF to PDF keeps all pages; other targets must preserve all pages or fail; SVG uses Trace or Embedded PNG per Settings; embedded output retains raster appearance and never claims vector tracing |
| `image.rotate` | 90° right, 90° left, 180°, extra angle from Settings | Transform | Multiples of 90° on JPEG without gain maps set orientation without recompressing pixels; HDR JPEG rotates base and gain-map pixels together; other angles rotate pixels with transparent corners, or the fill color when the format has no alpha, subject to the HDR preservation guard in section 3.5 |
| `image.flip` | Horizontal, Vertical | Transform | Pixel flip, orientation reset to 1 |
| `image.trimBorders` | — | Transform | Removes uniform borders matching the corner color within tolerance |
| `image.background` | Remove, Green Screen, Blue Screen, Custom Color, Blur, Color Key | Transform | Subject mask from Vision `GenerateForegroundInstanceMaskRequest` (all instances), person mask option, or color key with tolerance; mask edges feathered 1 px; Remove outputs alpha and converts to PNG when the source format has no alpha (JPEG, BMP) |
| `image.backdrop` | Light, Dark, Blue Gray, Sand | Derived | One still image becomes `<name>_backdrop.png`: the unscaled source inset by padding of 8% of its long edge on a diagonal two-tone backdrop, clipped to continuous corners of radius 1.5% and casting one black shadow (30% opacity, blur 3.5%, drop 1%); transparency inside the corners shows the backdrop; keeps the color space and pixel density but no other metadata; HDR is tone-mapped to SDR with a warning; animated and multipage inputs fail |
| `image.stripMetadata` | All, Location Only, Selected Fields | Transform | Pixels untouched for JPEG (`CGImageDestinationCopyImageSource`), PNG and TIFF (stored pixels with new metadata); HEIC re-encodes at the settings quality because macOS keeps its metadata otherwise (ADR 0010) |
| `image.ocr` | Copy text, Save as .txt, Show | Clipboard, Derived, Report | Vision `RecognizeTextRequest` accurate, language correction on, languages from settings with automatic detection |
| `image.toPDF` | — | Derived | One PDF from all selected images, initially in natural filename order; Page order panel when more than one image |
| `image.join` | Vertical, Horizontal, Grid | Derived | Join two or more still images in natural filename order. One submenu under More by default. No window. Save `<first>_joined.png` or `.jpg` beside the first sorted input, with section 3.5 collision numbering and Undo (ADR 0099). |
| `image.toGIF` | 10 fps, 5 fps, 1 fps | Derived | Make a looping GIF from two or more still images in natural filename order. The first image sets the canvas; remaining images are scaled to fit and centered |
| `image.frames` | — | Derived | Export every frame of a GIF, APNG, animated WebP, or HEICS image as numbered PNGs in a new folder named after the image. A still image fails with a message |
| `image.aiRename` | — | Rename | Section 10 |

Join Images uses oriented dimensions. Vertical matches the narrowest width and
Horizontal matches the shortest height. Grid uses the smallest width and
smallest height as its cell, with `ceil(sqrt(count))` columns filled row by
row. Images fit without enlargement, rounding to the nearest whole pixel
(minimum one). Grid images are centered, with an odd extra pixel on the right
or bottom. Padding and empty cells are transparent. There are no gutters.

The host draws one ImageIO thumbnail at a time. A filled, opaque layout of
JPEG, HEIC, HEIF or AVIF photos uses the configured JPEG quality (85 by
default). Alpha, grid padding, other source formats or a canvas edge over
65,500 pixels select PNG. The canvas and largest decoded thumbnail must fit
the shared 1 GB working buffer limit in section 13.

The result is SDR, tagged sRGB or Display P3 when any input is wide gamut.
For Apple and ISO gain-map photos, Join draws the SDR base, omits the gain
map and records an HDR-to-SDR note with the result. Native HDR pixels
and HDR metadata without a usable SDR base require an SDR copy first.

Section 4.1 filename-only pruning hides Join for mixed kinds, GIF, APNG,
WebP, HEICS, vector images and icon containers. The host rejects multiframe
or multipage sources, including APNG with a PNG extension. HDR and sequence
refusals identify the offending file.

Image property-loss checks apply to conversion, compression and platform
presets, geometry, background edits, metadata re-encoding, and PDF exports.
They inspect actual alpha samples and HDR signals in every frame or page.
Always-Derived exports, including PSD, RAW and PDF, keep that mode even
when Replace is selected. PDF retains alpha directly. JPEG and BMP flatten
using the configured custom background color, with the section 3.5 warning.
GIF and traced SVG retain binary alpha only. Partial alpha follows the same
flattening policy; embedded-PNG SVG retains full alpha.

TIFF metadata stripping reads, filters, and writes each page's own metadata
with its stored pixels. It skips only when no page has a selected field to
remove. Multipage rewrites retain the cumulative image allocation budget.
Other TIFF transforms omit descriptive fields on every page and reset
orientation after pixel transforms.

Resolution & Size is distinct from compression: resizing has no byte target,
uses existing format/quality settings, and preserves aspect ratio. The new
360/480/720-pixel image presets and 360p video preset never enlarge; smaller
inputs skip with a reason. Video p values refer to the short edge.

### 8.1.1 Photo and video editor

The editor opens from Finder and Services. Its initial content size is
1280×720, constrained to the active screen, with a 960×600 minimum; a single
source names the window. Window proportions do not change the source or output
aspect ratio. Like common media editors it always uses the dark appearance. A
unified toolbar centres Video (video only), Adjust, Styles, Crop and Markup,
and keeps Compare with Original (a half-filled circle, distinct from pane
glyphs), session Undo/Redo, Cancel, a prominent split Save button and the
Inspector toggle (the system trailing-sidebar symbol, Option-Command-I) at its
trailing edge. Undo is a split control whose dropdown offers Reset All
Edits; there is no separate More menu. A large viewer sits left of the system
inspector column, 300 points wide and resizable from 260 to 380. Hiding the
inspector is remembered for the window's session across tools. Photo Markup
has no inspector (section 8.1.2), so the toggle is off and disabled there;
entering and leaving it animates the inspector and the canvas together, and
Reduce Motion makes the change instant. While the inspector is hidden, save
progress, save problems and new-file reasons appear in the viewer's status
area under the viewer instead of the inspector foot. Aspect ratio tiles put
Freeform and Original Ratio on their own row so no title is cut off.
Video adds a transport bar under the viewer (position/duration clock, previous
frame, play/pause, next frame, preview mute, loop and Save Frame) and a
full-width timeline with Split, Freeze Frame, Reverse, Duplicate, Delete, a
segment menu, Remove Silence…, Add Music…, Add Videos… and zoom. Clicking the
clock makes its time editable; Return seeks there. Photos show Fit, 100%, 200%
and 400% under the viewer, plus pinch zoom and Command-plus, Command-minus and
Command-0, and Z toggles 100%. Percentages count real pixels: 100% is one image pixel per screen
pixel, as in the Finder Preview image viewer. Fit is an explicit state; at Fit,
and at any pinch or keyboard level between the steps, the current percentage
appears beside the control. Resizing the window keeps a chosen percentage, an
image smaller than the viewer can still zoom out to 100%, and Crop always
previews at Fit. The inspector groups adjustments into Light, Color and
Detail, shows styles as a two-column grid of thumbnails of the photo or the
selected segment's first frame in each style, redactions included (ADR 0106), and uses tiles for Rotate Left, Rotate Right, flips and
aspect ratios. Rotating and flipping act on the picture as shown, in any
order: the crop, the straightening angle and markup stay on the same content. Video's inspector holds only selected-segment controls (Start,
End and Length as m:ss.sss timecode, speed, volume, fade) and source notes.
Speed is a 0.5×/1×/1.5×/2×/4× segmented preset plus one numeric custom field.
**Apply Adjustments to All Segments** copies the selected segment's
adjustments, and **Apply Style to All Segments** copies only its style.
Without a selected segment, segment controls are disabled and the inspector
reads "Select a segment in the timeline to adjust it." A separate pinned Export
section with output resolution sits above the pinned foot, which shows output
size, video duration, save progress and validation or save problems. Photo
lists offer Copy Edits to Selected and Copy Edits to All Photos. Unchanged or
invalid edits disable Save.

**Save, close and quit.** Clicking Save or pressing Return always saves a new file and preserves the original.
The editor stays open and disabled while its batch runs, showing JobCenter
progress and a Cancel Saving button (an x in a circle) in the foot, or in the
viewer's status area while the inspector is hidden. Success closes it. Failure
keeps it open with the first item's one-line reason and Save enabled for a
retry; cancelling through that button or Activity keeps it open silently with
every edit. Closing the editor never cancels the save.
Each editor window is idle, asking or saving, and one check decides whether
it may close: a running save (including the settling before its job starts)
refuses; edits still arriving (trim, Markup range and split frame snaps, music
loading, adding videos, reversing) are pending; otherwise the window needs
saving when what saving would write differs from the last save, when its
output must be written although nothing was edited (a joined set of videos
or a prefilled range, until a save writes it), or when a typed number or
in-place text is invalid. Values that cannot change the output, such as a style
intensity without a style or both flips with a half turn, do not count, and
Save with nothing to write closes without creating a job. Every edit kind
counts, including Copy Edits and Auto Enhance (its analysis only previews the
correction already recorded); Undo back to the last saved state and Reset All
Edits do not. The close button shows the standard edited dot whenever the
window could not close at once. Input-method text being composed is accepted
before the check, and the check reads invalid fields before anything can
move focus and clear them.
Closing the window, Cancel and Command-W while saving refuse and bring the
window forward with its progress. While pending they wait up to two seconds
for the edits to land, then decide again, treating edits still not landed as
needing saving. A window that needs saving shows the standard document sheet,
"Do you want to save the changes made to the document “name”?" and "Your
changes will be lost if you don’t save them." (Japanese
「書類“name”に加えた変更を保存しますか?」 and 「保存しないと、変更内容は失われます。」,
AppKit's own strings; several files use the window title as the name),
offering Save, Don't Save (Command-D) and Cancel. Its Save is exactly the
toolbar Save: it settles typed values, in-place text, trim and Markup range
snaps and music loading first, and the window closes only when that save
reports success and nothing is left to save; failure, cancellation or an
unavailable Save keeps it open and idle with the reason shown. Don't Save closes
at once, Cancel returns to idle, and another close request while the sheet is
up only brings it forward. Nothing is queued: a refused close is not retried
later.
Quit (menu, Command-Q, Dock, logout) is answered at once. With no editor
asking, saving, pending or needing saving it goes ahead; otherwise MacEase
refuses termination and then shows one app-modal alert in AppKit's quit
wording: "You have N MacEase documents with unsaved changes. Do you want to
review these changes before quitting?" (「変更内容を保存していないN個のMacEase書類があります。
終了する前にこれらの変更内容を確認しますか?」), "If you don’t review your documents,
all your changes will be lost." (「書類を確認しないと、すべての変更内容が失われます。」),
with Review Changes… (変更内容を確認…, default), Cancel and the destructive
Discard Changes (変更内容を破棄). Review Changes brings each such editor
forward for the user to close one by one and quit again; Discard Changes
closes every editor and terminates in the same main-actor turn. While any
editor is saving, Discard Changes is not offered and the text reads "A save
is in progress. Quit again when it finishes." (「保存中です。完了してから、もう一度終了してください。」);
a quit request made while the alert is up is refused without a second alert.
No window closes with edits the user did not answer for.
Escape never closes the editor: it ends in-place text editing, cancels
an active crop or Markup drag and restores the values and the Undo and Redo
history from before it,
deselects the Markup item, hides the ruler, returns to Select, and otherwise
does nothing (ADR 0104).

**Menu bar and keyboard shortcuts.** While an editor is open, MacEase shows its menu bar: it becomes a regular app
(Dock icon, menu bar, Command-Tab) when the first editor window opens and
returns to an agent only after the last editor window has finished closing,
so a vetoed close or an editor opening as another closes never flips it, and
each switch is checked and logged when refused. Settings, Activity, Welcome,
the status item, Finder Preview and the storage bar work in both states. Edit
holds Undo, Redo,
Cut, Copy, Paste, Delete (the selected Markup item or video segment) and
Select All, then video Split (Command-B) and Freeze Frame (Option-F); text
fields keep their own editing. View holds Show/Hide Inspector
(Option-Command-I), Zoom In (Command-plus), Zoom Out (Command-minus), Actual
Size (Z, which returns to the previous level when pressed again, as in Photos),
Zoom to Fit (Command-0), Compare with Original (hold M; it also ends when the
window or MacEase stops being active, because the key-up never arrives) and
Previous/Next Photo
(Left and Right Arrow for several photos when no Markup item is selected and
Crop is not open). Image holds the tools, with A, S and C for Adjust, Styles
and Crop (C keeps selecting the segment in video), Rotate Left (Command-R),
Rotate Right (Option-Command-R), Flip Horizontal, Flip Vertical, Auto Enhance
(Command-E, photos), Reset All Edits, video Save Frame (Shift-Command-S) and a
Markup Tools submenu with Select (V), Pen (P), Marker (H), Pencil (N), Eraser
(E), Redact (X), Ruler (R) and Text (T), enabled in Markup. Edit adds
Duplicate (Command-D) after Paste, and an Arrange menu holds Bring to Front
(Shift-Command-F), Bring Forward (Option-Shift-Command-F), Send Backward
(Option-Shift-Command-B) and Send to Back (Shift-Command-B), the keys of
Keynote for Mac (ADR 0106). Items enable,
check and retitle with the editor, and the keys follow Photos for Mac.
Single-key commands never fire while a text field, the palette or another
control has focus; the menus and the keys share that rule. Outside Markup
Tools no single-key command uses a Markup tool letter.
After partial photo success, saved photos leave the session; retry saves only
the remaining photos, including after cancellation. Undo/Redo retains only the
remaining photos' edits. Saving pauses active playback. Keyboard shortcuts also
leave the workspace disabled while saving, including playback and transport.
The dropdown offers **Replace Original**, with a secondary hint that the original
goes to the Trash and can be undone. The editor ignores the global output-mode
setting. Each action resolves one settings snapshot used for both batch planning
and execution, so new-file saves use the `_edited` name and replacement saves
do not add new-file naming. Replace Original is disabled for multiple video
sources, sources requiring a new file, and HDR color edits. Only these forced
cases show a one-line reason in the output summary. Photo selections evaluate
every changed photo already opened in the editor; unopened photos keep the
engine's per-photo HDR rule. Preview SDR permission
follows source and edit requirements, independently of the global setting.

Both media types offer exposure, brightness, contrast, highlights, shadows,
saturation, vibrance, warmth and tint; more warmth always renders warmer
(redder against blue) and less renders cooler; more tint always renders more
magenta (red and blue against green) and less renders greener. Photos also offer black point, sharpness,
noise reduction and vignette. Styles are Original, Vivid, Warm, Cool, Dramatic
and Monochrome with adjustable intensity; these are independent presets and
claim no compatibility with Apple's Photographic Styles. The Styles inspector
shows them as a two-column grid of 4:3 tiles, each the current photo (or the
first frame of the selected video segment) with that style at full intensity
over the current adjustments, crop, rotation and redactions, without drawings,
named underneath; the selected style has a 3-point accent ring. Tiles render
off the main actor from a 320-pixel still taken from the preview's downscaled
source, are cached for the last four photos or frames and their edits (style
and intensity excluded), and SwiftUI cancels a render when the photo, segment
or edit changes; until a tile arrives its place is a plain fill. A 12 MP photo
shows all six in about 25 ms after the preview, 41 ms from a cold source, with
no main-thread stall over 3.1 ms (ADR 0106). Photo Auto Enhance
analyzes the original once per source and retains its correction before manual
adjustments. Histograms and slider tick rows are not displayed or computed.

Crop supports corner/edge drags with the system resize pointers, moving the
selection with the grab pointer, rule-of-thirds lines only while dragging,
percentage fields,
free/original aspect, 1:1, 4:3, 3:2, 4:5, 16:9 and portrait/landscape switching.
Quarter turns, horizontal/vertical flips and ±45° straightening share the
geometry model. Straightening fills the canvas without introducing corners.
Coordinates are normalized, top-left, after source orientation and before
output resize. Processing order is source orientation, geometry/crop,
automatic correction, style, manual adjustments and output resize. Preview and
export use the same Core Image transforms and color processing.

Video has a single-source segment timeline with independently scrubbed output
playhead, selected-segment trim handles, numeric source start/end, actual-frame
stepping and timeline zoom. Command-B splits the selected segment at the playhead;
Backspace deletes it and closes the gap. Visible buttons and the context menu
provide split, delete, duplicate, and move left/right; drag-and-drop reorders
segments. With one segment, dragging across it scrubs instead. A duplicate receives a new identity. Split children inherit adjustments.
Each mutation or completed drag is one session Undo operation. A slider drag or
a numeric field edit is one Undo step; Start and End commits are separate,
ordered steps that always leave a valid range, and Undo/Redo cancel a pending
boundary edit. Up Arrow and Down Arrow move the playhead to the previous or next
segment boundary. "Preparing preview…" appears only when preparation takes
longer than 300 ms. Editor shortcuts match characters rather than key
positions, except named arrow keys, and leave text fields alone. Text editors keep
their normal editing keys. C selects the segment under the playhead. Empty
timelines disable playback and Save, retaining Undo.

The timeline follows the playhead. An explicit move (arrow keys, J/K/L, a
ruler click, the clock or a VoiceOver adjustment) scrolls the playhead into
view. Playback pages forward only while following is on: starting playback
with the playhead visible turns it on, and a manual scroll or pinch zoom turns
it off. The timeline never scrolls during a trim or playhead drag.

For VoiceOver the timeline is a layout area labelled "Timeline" (Audio Trim's
is "Waveform"). The playhead is an adjustable element whose increments step one
frame, valued "time of duration". Each segment reads "Segment 2 of 4", with the
source file name when several videos are joined, then its start, end and length
and Freeze Frame, Reversed, a speed such as 2× or Selected. Markup bars read
their item, such as "Box 1", with "part 1 of 2" when one item shows in several
places; the music bar reads "Music" with the song, range and volume; and while
Remove Silence… is open, each hatched range reads "Pause to remove, 1 of 3".
Pressing an element selects it. Segments offer the context menu's edits as
VoiceOver actions (Set In Point, Set Out Point, Split, Insert Freeze Frame,
Reverse Segment or Play Segment Forward, Duplicate, Move Left, Move Right and
Delete), each one Undo step and none while a reverse or save runs. Music and
segment volume sliders speak percentages, and the playhead clock says that its
time can be edited. These semantics have not been checked in a real VoiceOver
session.

A control disabled for a reason the user cannot see states the reason in its
tooltip and VoiceOver hint, for example "Place the playhead inside this
segment to split it.", "A freeze frame can’t be reversed.", "Reverse works on
segments up to 1:00 long. Split this segment first.", "This video has no
sound." or "Up to 500 items." Remove Silence… is disabled when nothing audible
remains, and the timeline context menu shows Reverse Segment checked on
reversed segments.

Speed (0.5–4×, pitch preserving), volume (0–100%), fades, color and styles belong
to the selected segment. Fade In and Fade Out (presets None, 0.25, 0.5, 1, 2, 3
and 5 seconds; at most 10) ramp the picture from or to black and the sound from or
to silence linearly in output time. Fades keep their lengths while they fit the
segment; when a later trim or speed change makes them overlap, both shrink
proportionally. Splitting keeps fades only at the outer edges. Older segment
records decode with no fades. Preview uses audio-mix volume ramps and the same
Core Image color scaling as export. Preview compositions, inserted ranges,
freeze ticks and audio ramps use a 60,000 time scale, which represents 59.94 fps
frame durations exactly; nanosecond edit times combined with 48 kHz audio need a
common scale above CoreMedia's 32-bit limit and silenced the preview after
cuts. Audio trim refuses fades longer than the kept
range and explains why inline. Geometry, crop, orientation and resolution belong to the entire
output. Segments may repeat or reorder source ranges. Preview and export share
the output-time mapping, and export encodes a continuous video/audio stream with
exact frame cuts. There is no keyframe/exact mode control in this editor. A temporary
playback copy never becomes the export source. Closing cancels tasks, releases
players and removes registered temporary files. No persistent edit project is
created. Each drag becomes one session Undo operation; preview generations
prevent older work from replacing the latest edit.

`ImageEdit` is a typed `image.edit` operation. `VideoEdit` accepts an ordered
segment array with source ranges and per-segment settings. Older records without
segments retain their single-range behavior and neutral defaults for geometry,
adjustment, style, volume and source stamp fields. Static images use existing decoders; animations and multipage
images are rejected without flattening. RAW edits use the decoded rendering
and derive a writable output. Source identity is checked at opening, saving and
after export; changes require closing and reopening the editor.

HDR color edits first tone-map to SDR, explain that a new SDR file is required,
and always preserve the original. Geometry-only
HDR edits retain section 3.5 protections: preserve supported gain maps, otherwise
refuse replacement or tone-map a new file with the existing warning. Preview
uses the corresponding SDR rendition when conversion is required. Unsupported
preview conversions disable saving and explain the failure. All exports retain
the shared staging, validation, conflict avoidance, Trash and history Undo path.

This release excludes multitrack editing, subtitle editing, generative repair,
curves/per-color adjustment, saved custom styles and batch application. Required
verification includes real-Mac rendering and interactions, output geometry and
color, JPEG/PNG/HEIC/HDR, combined video timing and volume, cancellation, both
save modes, source protection, temporary cleanup and large-media performance.
Run `make lint` and `make test-device` (includes the build), followed by three fresh-context
GPT-6.1 Sol/high reviews: features/UI/spec, corrected output/safety/concurrency,
and final release candidate with physical-machine evidence. Fix reproducible
harmful findings without speculative complexity (ADR 0039).

### 8.1.2 Editor markup, frame and sound tools

**Markup** (photos and videos) puts its tools in a floating Liquid Glass
palette centred at the bottom of the viewer: Select (V), Pen (P), Marker (H),
Pencil (N), Eraser (E), Ruler (R), Redact (X), a colour well and an Add (+) menu with Text (T),
Rectangle, Ellipse, Line, Arrow and Redaction.
Option-Command-P or the palette's grabber minimizes it to a pill showing the
tool and colour; clicking the pill restores it; the grabber is at least 20
points tall. Pen, Marker, Pencil, Eraser and Ruler are tool silhouettes rising
from the palette's lower edge, each ink with an outlined band in its colour;
the selected tool or shown ruler rises further, Select and Redact are tinted,
and with Reduce Motion nothing slides. Hovering lifts a silhouette 2 points
and gives Select and Redact a faint fill; pressing scales a tool to 96% at
once; with Reduce Motion hovering only fills and pressing dims. A selected
tool whose next click opens options shows a small upward chevron, and its
tooltip says so ("Pen: click for thickness and opacity"). Increase Contrast outlines the palette,
the tools and the ruler; Reduce Transparency makes the palette and the ruler
opaque. Each ink keeps its own colour, thickness and opacity (10% to 100%); defaults are black pen, half-transparent yellow marker and dark grey
pencil. Clicking the selected ink again opens its thickness and opacity.
Dragging with an ink draws a freehand stroke, one Undo step that stays
unselected; Shift draws a straight line from the start, and a click without
movement on an item selects it instead. While hovering, a ring shows the
brush's size and colour. Strokes select, move and resize by their bounding
box like shapes. Dragging the Eraser removes every whole stroke shown when the
drag starts that its 12-point ring touches, as one Undo step, so strokes of
other clips or outside the current frame stay; it never erases shapes, text or redactions, so a
redaction cannot be uncovered by accident. The Ruler is a 56-point
translucent bar across the image with ticks every 10 points and its angle at
the centre; it is view state, not an edit, and Undo ignores it. Dragging the
bar moves it; dragging either round handle on it, or rotating with two fingers
on a trackpad, turns it, snapping within 2° of each multiple of 45° with an
alignment haptic. `[` and `]` turn it by 1° (15° with Shift). VoiceOver reads
it as one element with its angle, adjusts it in 15° steps and offers Move
actions. An ink stroke that starts within 20 points outside either long edge
follows that edge, clipped where the edge leaves the image; the stroke shown
while drawing uses the same points. Clicking the selected Redact tool again
opens Mosaic, Blur or Solid with the note that mosaic and blur can sometimes be
partly reversed and solid cannot. With a redaction selected, clicking Redact
or the selected Select tool shows and changes that redaction's style in place,
keeping its region and Visible Range, as one Undo step. The palette's colour
control is the standard `NSColorWell` (default style), which opens the system
colour panel, followed by the last eight colours used in this run of MacEase,
newest first in two rows of four (shared by every editor; a colour dragged in
the panel counts once it rests for 0.6 s, and choosing a recent colour moves it
first), and an eyedropper button that shows the same system magnifier as Pick
Color from Screen and applies the picked colour. Any sRGB colour is allowed and
wide-gamut picks clamp into sRGB. Sizes have five steps. With an
item selected, the colour well, the selected Select tool's popover and the
item's context menu (Edit Text, Redaction style, Thickness, Delete) restyle that item
(the colour well, sizes and opacity restyle every selected item that has them), and a
continuous colour or slider drag is one Undo step; otherwise they set the style
of new items. Inserted items appear selected at the centre of the visible part
of the image, sized to it, and the tool returns to Select; a box too small for
the 1% minimum at deep zoom grows to it, inside the image. Text is one line of 1 to 200 characters, edited in
place over the image and applied only after input-method composition is
committed; new text opens for editing, and clicking selected text again, Return
or Edit Text reopens it. Committing empty text removes the item. Dragging a
text corner steps its size. An edit holds at most 500 markup items. In the
viewer, dragging with Redact creates a region, clicking selects an item,
dragging moves it, rectangles and ellipses have eight resize handles that keep
their screen direction under flips, rotation and straightening, and lines and
arrows have endpoint handles. Photo Markup hides the inspector so the viewer
has the full width; save progress (a progress bar and "Saving…"), save
problems, the reason a save makes a new file (such as HDR becoming SDR) and
the drawing limit ("Drawing limit reached. Erase or delete a drawing to draw
more.") appear in the status area at the leading end of the bar under the
viewer (section 8.1.1), never over the image, fading in and out.
**Selection, clipboard and layering.** Video Markup keeps an inspector with the item list and the Visible Range.
Shift-click or Command-click adds or removes an item from the selection, and
Select All selects every item shown at the viewed frame; dragging any selected
item moves the selection as one, stopping the whole group at the image edge.
Handles and in-place text need exactly one selected item; while several are
selected, every selected item stays marked, boxes, text and drawings by their
outline and lines and arrows by hollow rings at their ends. Cut, Copy, Paste,
Duplicate and Delete work on the selection from the Edit menu and the viewer's
context menu, which also lists the Arrange items. Copy writes only the items'
own geometry, style and text in normalized source-canvas coordinates under
the private pasteboard type `io.github.tky27.MacEase.markup-items`, so another
open editor can paste them; Paste validates each item, adds them in front and
selects them. Cut deletes only once the clipboard has accepted the items;
otherwise it keeps them and reports "The clipboard could not be updated. Try
again." Paste and Duplicate place a copy 2% of the viewed image down and
right of any identical item already there (repeating while it would still
cover one, the other way at the edge), so a paste into a different image lands
at the same place. Option-dragging a selected item copies it once the pointer
travels three points and moves the copy; video copies made by Duplicate or
Option-drag keep the original's Visible Range, while pasted items get the
range of new items. A copied redaction is a redaction. A redaction is moved,
resized, cut, copied, duplicated, arranged, nudged or deleted only while the
Select or Redact tool is active; with a drawing tool or the eraser, every
command, key and accessibility action applies to the selected drawings and
leaves selected redactions untouched, though they stay selected. Arrange reorders within drawings and within
redactions, because redactions always render under drawings; an item already
in place leaves its command disabled. Holding Shift while dragging out a
redaction makes it square in image pixels, while dragging a resize handle
keeps the item's proportions, and while dragging a line or arrow endpoint
snaps it to 45° steps in image pixels. Each of these is one Undo step; a
paste or duplicate that would pass 500 items or the stroke point budget adds
nothing and shows "Up to 500 items." or the drawing-limit message in the
status area until an item is deleted or added.
Delete removes the selected items, the arrow keys nudge them by one image
point (ten with Shift) in screen directions, a held arrow key is one Undo
step, and Escape deselects, then hides the ruler, then
returns to Select. While a palette or other control has keyboard focus, plain
keys such as Space, Return, the arrows and tool letters go to that control
rather than to playback or markup shortcuts; with keyboard navigation on, Tab
reaches every palette control in order.

**Masked source pixel stage.** Markup is stored in the oriented source canvas, before crop, rotation and
flips, in normalized top-left coordinates (ADR 0070). Redactions are rendered
into the source pixels before geometry and colour adjustments, so they stay on
the covered content after a later crop or rotation; a rectangle drawn on a
straightened image stores its bounding box, so it covers at least the dragged
area. Redaction extents round outward to whole source pixels. One stage turns
the decoded source pixels and their redactions into the masked source, at the
source's own resolution: solid regions become black first, then every mosaic
and blur region reads that image, whatever order the redactions were made in,
and the result is fixed before anything reads it. Every saved photo and video
takes its pixels only from that stage: geometry, scaling, colour adjustments,
styles, auto-enhance analysis, shapes, text and ink, frame stills, and joined
clips, which are masked at each clip's own resolution before they are scaled to
the canvas. Previews use the same stage. For saved files no output pixel
depends on a decoded source pixel under a solid redaction, and decoded pixels
under mosaic or blur reach the output only through the block means or blurred
values (ADR 0101). The photo mask stage copies source samples outside its
regions exactly when it can retain the source layout and system colour
profile. Geometry and colour processing then render that masked source. Even
successive saves of the same SDR edit to lossless PNG or TIFF can differ as
the Metal shader cache warms. In the far-pixel tests without auto-enhance or local adjustments,
8-bit RGB and grayscale matched exactly. A few 16-bit integer and half-float
RGB samples differed by one representable step. Other edits showed larger
differences, so saved bytes have no general repeatability bound. Solid
redactions still replace the covered source before any of these operations
(ADR 0107). A masked photo whose profile the system did not make is converted
as described under masked output.
Auto-enhance analyses the masked photo, so adding a redaction can
change its corrections and every pixel with them; highlights, shadows, noise
reduction and sharpness read masked pixels within their radius; an HDR photo
is masked before it is tone-mapped by the masked pixels' own headroom; and
lossy encoders (JPEG, HEIF, WebP, AVIF, JPEG XL, H.264, HEVC) may change any
pixel. CMYK, indexed and packed sources are first converted to RGB at their
depth and get only the solid, mosaic and blur guarantee. While a redaction is dragged the
preview builds the same stage on the GPU instead. The guarantee is defined on
decoded pixels, and decoding can tie pixels next to a redaction to covered
content: chroma upsampling reaches up to one pixel past a 4:2:0 or 4:2:2 chroma
sample, and in H.264 or HEVC a change under a redaction changes decoded pixels
across the frame, so a redaction must cover its content with a margin
(docs/spikes.md). Reversed segments are exported from MacEase's HEVC
intermediate, so for them the guarantee holds for the intermediate's decoded
pixels. The editor's preview of an HDR photo is tone-mapped by the unmasked
photo's headroom; it is never saved. Video HDR is tone-mapped by the decoder
before masking, using the stream's HDR metadata.

**Masked output.** A photo, video, joined video or frame still saved from an
edit with any redaction is masked output, decided by one predicate (ADR 0103).
As with other edits, no descriptive fields are inherited (ADR 0118).
A masked photo uses a system color profile. MacEase converts pixels to
the narrowest of sRGB, Display P3 and Adobe RGB that holds the source's
primaries, or Display P3 when none does, and that system profile is embedded.
For masked HDR photos, the SDR output uses sRGB or Display P3 as in section
8.12. A gain map discarded by masking cannot supply pixels to the conversion.
Masked video keeps the track language code and omits extended language
tags, which can contain arbitrary text. Masked output excludes embedded
thumbnails, auxiliary images, Live Photo identifiers and attachments.
Files with a second video or audio track are refused. Other streams are
left out. Masked outputs inherit the creation and modification dates of the
file but not its Finder tags or Finder comment, which can hold any text, and
Replace commits them with new file metadata only, so no extended attribute,
resource fork or custom icon of the original carries over. A masked photo
warns when its HDR gain map is removed. The guarantee excludes the original
in the Trash, frames outside a redaction’s time range, block means and
blurred values from Mosaic and Blur, and audio. Reversed segments and
fallback intermediates are unmasked copies in
MacEase's staging, removed when the segment is unreversed, the editor or job
ends, or at next launch. Canary tests plant random data, its Base64 and hex
text and the source's path in every channel a test can write, prove each one
was planted, and check that no saved byte, decoded text run, inflated stream,
metadata string, decodable image, track sample, attribute, Finder tag or
leftover staging file holds it. Generated metadata cases check the saved
output for inherited fields. Mosaic divides the
region into blocks starting at its bottom-left corner and replaces each block
with the mean of the pixels it covers; blocks at the region's edges and regions
narrower than one block average only the pixels inside the region. Pixels
outside the region stay unchanged at every preview scale. A joined clip of
another size uses the canvas grid scaled to its own pixels.
Shapes, lines and text are drawn after geometry and colour on the output, upright
and never mirrored, text outlined in black or white by contrast. Strokes are
drawn at the same stage but follow rotation, flips and straightening like
content; PencilKit rasterizes their pen, marker and pencil ink inside the
engine in the light appearance, so black ink stays black in the dark editor,
and a stroke holds at most 4,096 points with at most 100,000 per edit. Drawing
drops points within a quarter view point or one source pixel, whichever is
smaller, of the stroke's path; when the
edit's budget runs out during a drag the stroke stops extending there, keeps
exactly what was drawn and the viewer says so from that moment; once the
budget is spent, ink tools cannot start a stroke and the viewer says why.
The stroke being drawn shows as a vector path until the engine render includes it, with the same width and
opacity: annotations blend in encoded sRGB, translucent strokes blend as
layers, and pencil grain is seeded by the stroke's identifier so every redraw
matches.
All markup sizes are defined relative to the full-resolution output so that
preview and export match. Compare with Original hides markup; the Crop tab
still shows redactions. Markup counts as a colour edit: on HDR media it forces a
new SDR file, and the editor says so before saving.

Video markup has a **Visible Range** in source time of its video: Start and End
fields, Start at Playhead and End at Playhead, and **Show for Whole Video**. New
items cover the whole source under the playhead. In the Markup tab, I and O set
the selected item's range so that it includes the frame at the playhead. Preview
and export select active items through one rule that maps the displayed source
frame, using that source's own frame rate, so a frame inside a range is covered
in both. An item survives split, reorder, duplicate and speed changes because
it follows source frames. A warning appears when the range falls outside every
segment. An overlay lane under the clips shows one bar per output range; clicking
a bar selects the item and switches to Markup.

**Save Frame** (the camera button or Shift-Command-S) exports the edited frame at
the playhead, with the export's geometry, colour, markup and fades, next to the
video in the thumbnail format from Settings, named `stem_frame_m-ss.mmm.ext`.
HDR frames are tone-mapped to SDR. It runs as its own batch while editing
continues; the output summary shows Saving Frame…, then the saved name with
Show in Finder, or the failure. It waits for pending boundary edits, and closing
the editor completes an export already planned.

**Freeze Frame** (timeline bar, segment menus, Option-F) splits at the playhead's
frame and inserts a two-second freeze as one Undo step. A freeze segment holds
one source frame with silent audio for 0.1 to 30 seconds, set in its Freeze
Duration field; it requires speed 1× and volume 0, cannot be trimmed, split or
reversed, and the inspector explains why those controls are off. Freeze clips
are cyan with a snowflake badge and have no trim handles.

**Reverse** (timeline bar, segment menus, and **Play Backward** in the
inspector's Direction section) renders the segment's source range backwards once
into a staged intermediate and then references it as an ordinary additional
source (ADR 0071). A segment can be reversed when its source range is at most
60 seconds; longer segments and freeze frames explain why not. Progress and
Cancel appear in the output summary, and timeline editing, geometry, markup,
resolution and saving wait meanwhile. Reversed clips carry a Reversed badge and
keep the source name; reversing again restores the forward range, including
trims made while reversed, without encoding again. The intermediate is HEVC at
quality 0.95 (Main10 for HDR, HEVC with Alpha for transparent sources) with
uncompressed 32-bit float audio. When reversing native SDR YUV frames,
preserve their BT.601 matrix and SMPTE C or EBU primaries. Decoding keeps
at most 256 MiB of pixel
buffers per group of pictures in memory and spills larger groups losslessly
compressed to staging on the source volume. Before decoding, a capacity check
estimates the largest group's spill, the audio, the output at uncompressed frame
size and a container allowance, and refuses with the required and available
space; it can refuse an operation whose compressed result would have fitted.
The source frame index is limited to 4 million frames. Intermediates stay
available to session Undo until the editor closes, so repeated reversal can
retain several. An edit with a reversed segment saves through the joined path: a
new H.264 MP4, with transparency flattened and HDR converted to SDR. The editor
shows that notice before saving and disables Replace Original. Save, Save Frame
and Reverse each apply stream consent per source file (section 8.2).

**Remove Silence…** opens a popover with Silent below (−60 to −20 dB, default
−40) and Pauses longer than (0.3 to 5 seconds, default 0.75). A cancellable
analysis measures each source's sound in 20 ms windows and caches the levels,
bound to the source's identity stamp, until the editor closes; a changed source
requires reopening. The popover reports "Removes N pauses (m:ss.s)", the
timeline hatches the ranges in red, and **Apply** cuts them as one Undo step.
Each cut keeps 0.12 seconds of sound on both sides. Pieces inherit their
segment's settings with new identities, only the outer pieces keep fades,
pieces shorter than two frames are dropped, and freeze and muted segments are
skipped. The popover explains when the video has no audible sound or when
nothing would remain. Escape and Return act on the open popover first.

**Background music** (Add Music…, Replace Music…) accepts MP3, AAC/M4A, WAV,
AIFF, CAF, FLAC, Ogg and Opus. One song plays once from output time 0 at a
chosen start position in the song and volume (default 30%), under the video's
own sound. When it outlasts the video it is cut at the end with a one-second
linear fade-out; a shorter song is followed by silence. A music lane under the
clips shows its length and fade, and a Background Music section in the
inspector holds volume, Start in Song, Replace and Remove, each one Undo step.
Export mixes the song at 48 kHz stereo and clamps the sum to full scale; it adds
an audio track when the video has none or every segment is muted. Preview mixes
natively without rendering the timeline first; songs that AVFoundation cannot
play directly, such as Ogg and Opus, use one cached PCM copy per file until the
editor closes. Preview can exceed full scale where the output device clips, so clipping material can sound different from
the export. The song is never written. Its identity stamp is checked when
saving starts and after export; a changed song stops the save with an
explanation.

### 8.2 Videos

The Edit Video panel defaults to the complete range, 1×, original resolution.
It previews output dimensions, duration and the current save policy. Cuts are
exact. Native
containers play directly through AVPlayer. Other supported containers use a
cancellable, low-resolution temporary playback copy; export reads the original. Playback speed also accepts arbitrary finite values from 0.5 to 4.
Speed changes use a common source/output timeline for video and audio. Slower
video repeats frames, without interpolation. AVAudioUnitTimePitch preserves
pitch through bounded offline PCM rendering; disk staging avoids retaining a
whole recording in memory. Audio offsets, gaps and tails retain their timeline.
For native MOV/MP4/M4V speed outputs, the final AVAssetWriter accepts PCM and
encodes AAC itself, preserving a standard priming edit list across players.
Its bitrate uses the existing sample-rate/channel-specific supported values.
WebM/MKV use Opus; AVI uses PCM, and FLV uses 44.1 kHz 16-bit little-endian PCM.
Playback-speed audio currently supports mono and stereo. Unsupported channel
layouts fail before output instead of silently downmixing.
Pitch error must stay within 1%; A/V synchronization error at the beginning,
middle and end must stay within the greater of one video frame and 20 ms.
All edits use the existing staging, validation, collision, Trash and Undo paths,
including HDR, transparency and playback protections.

Containers: MP4, M4V, MOV through AVFoundation; MKV, WebM, AVI, FLV through
the in-house demuxers. Video codecs: H.264, HEVC, ProRes, MPEG-4 Part 2 and
MJPEG through VideoToolbox; VP8 and VP9 through libvpx; AV1 through VideoToolbox
when `VTIsHardwareDecodeSupported(kCMVideoCodecType_AV1)` is true, otherwise
dav1d. Audio codecs: AAC, MP3, PCM, ALAC, AC-3 through AudioToolbox; Opus and
Vorbis through libopus and libvorbis; FLAC through AudioToolbox. Inputs the
native engine cannot decode, such as WMV, ASF, MPEG program and transport
streams, VOB, RealMedia, MXF, DV, 3GP, Ogg video, or DTS, E-AC-3, WMA and other
audio inside a supported container, are decoded through the staged fallback of
section 25.3, and their results are always saved as new files. The native
error, naming the codec, is kept when the fallback cannot decode the file
either.

Transform operations in either output mode refuse inputs with more than one
video track or more than one audio track before writing an output, because the
pipeline selects the first track of each kind. Explicit exports such as
thumbnails, animation, and audio extraction select the required tracks and
report omitted streams. A new-file Transform is not permission to drop streams.

Content the pipeline cannot carry over is never dropped without the user's
consent (ADR 0075). The kinds are timecode, subtitles, closed captions,
chapters, attachments, timed information beyond the descriptions below,
extra audio, extra video and other data.
Before encoding, a transform inspects the input and stops the item with
`unpreservedStreams`, naming every kind it would leave out; nothing is written.
Activity presents this as a question (section 6), the video editor and Add
Videos… ask in a sheet before opening, and Audio Trim and
Audio Enhancement ask before running. Consent is recorded per file as the file
stamp taken before inspection (size, modification date and identity) together
with the kinds that file reported. It is applied only while the file still
matches that stamp: if the file is replaced while a sheet is open, approving
inspects the new file and asks again, and a run whose input changed fails as
changed without touching the new file. Consent for one file never covers
another, and consent for other data never authorizes discarding another audio
stream. A result whose content was left out carries the note **Left out, as you
confirmed: {kinds}.** Where no question can be asked, the failure names the
file and the content and says that nothing was changed. Removing audio only
permits the requested audio omission.
Explicit Derived exports report other stream omissions while keeping the
original. No frame, stream, playback property, alpha, or channel loss is silent.

Settings > General > **If some content can’t be kept** defaults to **Ask**
(ADR 0086). **Save without it** is carried on the operation request and enforced by the engine before encoding against the
item's actual commit disposition: an item whose result is saved as a new file
continues once without the reported kinds, keeping its ordinary warnings, a
`streamsOmitted` note, history, Undo and notification; a real replacement
always asks. Continuation checks the identity-bearing input stamps again, and
an input that changed stops as changed without running again. A refusal after
encoding has begun is not continued automatically. The editor's open and
Add Videos… sheets, Trim and Enhance keep their own questions. Settings saved
before this choice existed decode as Ask, and Reset All restores Ask.

MOV outputs of timing-preserving operations carry an AVFoundation-readable
timecode track natively in the same AVAssetWriter session as the video; no
FFmpeg remux, atom transplant or regeneration is involved. All real samples are
validated before encoding; payload, format description, sample count, frame
duration and quanta, flags, presentation and decode times, durations, track
association to the video, enabled state and language are preserved
exactly, and zero-sample markers are skipped. The writer uses the least common
multiple of the movie and timecode time scales; when the source movie duration
was rounded, the track duration may differ by strictly less than one source
movie tick while every real sample still matches. An empty timecode track, a
malformed sample, several format descriptions, an unsupported or clipped edit,
or a time scale that cannot be represented falls back to the consent question
before encoding. The output is verified against the original after encoding;
the rare mismatch found then also falls back to the consent question, in
Activity, which reruns with the merged consent bound to
the unchanged source stamps. Writer, read, file-system and source-change
failures keep their own errors. MP4, M4V and other containers,
timing-changing operations and target sizes that allow frame-rate reduction ask
for consent instead. A file whose timecode the user already agreed to leave out
is never carried again. Timecode plus subtitles asks only about the subtitles
when the timecode can be carried. Subtitles, chapters, attachments and other
kinds, including those in MKV, are not carried.

Every AVFoundation entry point in the engine and the app opens media through
one constructor that sets `AVURLAssetReferenceRestrictionsKey` to
`forbidAll`, and `AVAudioFile` entry points first reject files with external
references (ADR 0077). A QuickTime reference movie that points to media in
other files therefore fails in conversion, compression, the editor,
thumbnails, animation export, Audio Trim, archive browsing and Finder Preview
with "This file refers to media in another file, so MacEase can't open it.
Export a self-contained copy in the app that made it." Errors other than a
forbidden reference are reported as themselves.

Resize, rotation, flip, frame-rate changes, exact trim, conversion and every
compression attempt preserve input alpha through HEVC with alpha or ProRes
4444 in MOV, and VP9 with alpha in WebM. Generic compression selects MOV or
WebM for transparent sources. Explicit codec/container constraints remain
binding. When they cannot carry alpha, Save as New File composites onto the
configured video rotation background and reports `videoTransparencyFlattened`.
Replace refuses before staging. Stream-copy edits retain existing alpha only
when the destination can carry it (ADR 0026).
Arbitrary-angle rotation keeps source transparency and leaves added canvas
transparent when the selected encoder preserves alpha.

Ordinary re-encodes preserve supported BT.2020 PQ/HLG through 10-bit HEVC
Main10, including transfer, primaries, matrix, mastering-display and
content-light metadata. Decode and geometry processing retain HDR precision.
HLG does not require mastering-display or content-light metadata. HLG encoding
disables VideoToolbox's automatic Dolby Vision generation; PQ retains its
static HDR metadata. Encoded outputs are reopened before commit to verify
these HDR properties; writer omissions fail without replacing the source.
Dolby Vision 8.4 sources use their HLG-compatible base layer. Ordinary edits
and compression in Save as New File encode HEVC Main10 when supported and
report `dolbyVisionRemoved`. Copy-based edits re-encode the base layer so
the output does not retain stale dynamic metadata. Replace refuses before
staging because these operations cannot preserve Dolby Vision metadata.
Verification compares the base-layer HLG configuration without requiring a
Dolby Vision record in the output. Other Dolby Vision profiles, mixed Dolby
Vision and non-Dolby Vision formats, and unsupported dynamic metadata refuse.
Targets requiring SDR, including H.264, animation and thumbnail exports, share the
Convert > SDR decoding path and report `videoToneMappedToSDR` in new-file
mode. Replace refuses before staging. Always-Derived exports keep their
resolved mode. Dolby Vision 8.4 SDR targets also report `dolbyVisionRemoved`.
Unsupported HDR decoding, dynamic metadata or incompatible source formats
refuse rather than silently lose HDR. BT.709 tags describe only SDR output.
Matroska/WebM Colour transfer and static HDR fields are detected before
decoding. Container-side HDR metadata currently refuses remuxing and editing
because these fields cannot yet be carried or tone-mapped safely by that
backend. HEVC HDR signalled entirely in parameter sets uses Main10 preservation.

Native MOV, MP4 and M4V remuxes and edits carry track language, preferred
volume, enabled state, full frame rate playback intent and representable alternate track
groups. A destination that cannot store a present property reports its typed
metadata-loss warning in new-file mode and refuses before staging in Replace.
The refusal follows the resolved result mode. Audio extraction, animation, thumbnail and
background exports warn even when General settings selects Replace.
Container conversion remains a Transform and follows that setting.
Omit descriptive tags on both containers and tracks, including QuickTime
locations, Matroska/WebM titles, SimpleTags and track names. In FLV, static
text descriptions in onMetaData can be omitted. Timed text, cue points
and unrecognized script data remain subject to stream consent.
A native metadata track can be omitted without asking only when all
its declared fields are recognized descriptions and it has no render
association. Unknown or mixed tracks still require consent.
TrackEntry LanguageBCP47 takes precedence over legacy Language regardless
of element order. Loss of language still requires the checks above.
TrackEntry FlagEnabled defaults to enabled when absent. Matroska/WebM outputs
retain it, and native outputs map it to the existing enabled-track setting.
Destinations without enabled-state storage use the enabled-state loss warning
for new files and Derived exports, and refuse Replace before staging. Output
verification detects changed enabled states in both native and Matroska/WebM
containers.
Alternate groups requiring omitted tracks are not reconstructed partially.
Compare native playback properties before commit to catch writer omissions
or normalization. Explicit Convert > SDR uses the same preflight and output
comparison. Permission to remove HDR does not extend to other playback
properties (ADRs 0026 and 0118).

Matroska/WebM display dimensions, display units and pixel cropping, and native
clean aperture and pixel aspect ratio, are read separately from coded
dimensions. Matroska/WebM copies retain the original container fields and map
representable native geometry to display dimensions and pixel cropping.
Native MOV/MP4/M4V copies retain representable clean aperture and pixel aspect
ratio. Re-encoding and image exports crop first, then apply the display aspect
before rotation, reflection or resizing. Pixel units retain the declared
display size; physical units and aspect-ratio units use the cropped height
with the declared ratio. Unknown units and geometry a destination cannot
represent use the existing track-metadata warning for new-file/Derived work
and refusal before staging for Replace. Copied output geometry is verified
before commit.

Lossless audio extraction retains the source ALAC/FLAC precision when
re-encoding. Unknown or unrepresentable precision refuses before staging.
PCM copies retain integer samples exactly, apply source trim/edit timing,
and fill initial delays and timestamp gaps with silence at the source depth.
PCM copies and audio re-encodes share timestamp continuity handling. Within a
container timestamp quantum plus sample rounding, consecutive PCM packets
advance by their sample counts instead of rounded container times.
They share the cumulative synthesized-silence limit in section 13.
Matroska laces retain contiguous timing from DefaultDuration or known codec
sample counts. BlockDuration is a fallback divided only among equal-sized
laces, never copied whole onto each packet. Unresolved later laces carry an
explicit continuation marker and never prevent demuxing unused tracks.
PCM copies and decoded audio advance continuations by their sample counts
without inserting silence or dropping overlaps. Matroska/WebM copies retain
unresolved laces in a single block. Copy paths requiring individual packet
timestamps refuse unresolved selected tracks during packet consumption with
the existing unsupported-codec error; raw elementary-stream copies remain
available.
Signed DiscardPadding trims from the start or end of the whole Block. Known
lace durations distribute that trim from the corresponding end. Unresolved
laces retain group padding through remuxing; decoding applies it to the whole
decoded group with a 250 MB buffer limit. PCM copies and re-encodes retain the
same valid sample range and presentation timing.
AVI/FLV and raw elementary audio copies refuse padding, except trailing padding
of CodecDelay audio, which section 13 leaves unsignalled. Ogg copies support
only positive padding on the final packet; native packet copies refuse
negative padding.
Other padded copies use the existing unsupported-codec error during packet
consumption, leaving re-encoding available.
Unsplit BlockDuration remains attached to its lace group. Timed video edits
also refuse unresolved video timing. Range copies may retain whole unresolved
groups but refuse cuts through them during packet consumption; excluded groups
do not prevent a trim. These input limitations discard staging, leave the
original untouched, and produce no output. Policy preparation does not scan
packets for unresolved timing. Incomplete output lace groups retain at most
250 MB of payload.

| ID | Presets | Mode | Behavior and acceptance |
| --- | --- | --- | --- |
| `video.resize` | 50%, 2160p, 1080p, 720p, 480p, 360p | Transform | Re-encodes video with the source codec family when it is H.264 or HEVC, otherwise the settings codec; audio is copied |
| `video.edit` | — (editor) | Transform | One video: time range, speed, resolution, geometry, color, style and volume in one export. Unchanged input disables Save. Segments support split, delete, duplicate, reorder and individual speed, volume and color; cuts are exact. HDR color edits always derive SDR. Section 8.1.1. |
| `video.speed` | 0.5, 0.75, 1.25, 1.5, 2, 4×, Custom Speed… | Transform | Multiple videos; finite custom values from 0.5 through 4, including fractional values. Preserve audio pitch. |
| `video.compress` | Discord, X, Instagram Reels, LINE, Email, 10 MB, 25 MB, 50 MB, 100 MB, High, Medium, Low quality | Transform | Section 8.10; bundled platform presets default to MP4 with H.264 High and AAC; edited presets honor section 9; generic presets use HEVC (`hvc1`) in the source container when it supports HEVC, else MP4 |
| `video.rotate` | 90° right, 90° left, 180°, extra angle from Settings | Transform | Multiples of 90° in MP4 and MOV set the track transform without re-encoding; other angles and containers re-encode with the fill color |
| `video.flip` | Horizontal, Vertical | Transform | Re-encode |
| `video.fps` | 24, 30, 60 | Transform | Frame dropping or duplication by timestamp; re-encode |
| `video.removeAudio` | — | Transform | Remux without audio tracks |
| `video.convert` | MP4, MOV, M4V, MKV, WebM, AVI, FLV | Transform | Remux when the target container holds the source codecs; otherwise MP4/MOV/M4V use H.264 or HEVC with AAC, FLV uses H.264 and AAC, MKV uses H.264/HEVC/VP9 with compatible AAC/Opus, WebM uses VP9 and Opus, AVI uses MJPEG and PCM |
| `video.toGIF` | GIF, GIF for X (15 MB), under Convert | Derived | In-house GIF encoder; regular GIF uses saved animation defaults, full duration unless a saved range is set; X preset respects 15 MB, 1280×1080 and 350 frames |
| `video.toAnimatedWebP` | Animated WebP, under Convert | Derived | libwebp animation encoder using saved animation defaults |
| `video.toAPNG` | APNG, under Convert | Derived | ImageIO APNG writer using saved animation defaults |
| `video.thumbnail` | First Frame, Middle Frame, Choose Frame… | Derived | PNG or JPEG per Settings, with saved quality and optional width limit |
| `video.frames` | Every Second, Every 5 Seconds, Every 10 Seconds | Derived | Numbered stills from time zero in a new folder named after the video. Uses the thumbnail format and color handling |
| `video.extractAudio` | Original, MP3, M4A (AAC), M4A (ALAC), AAC, WAV, AIFF, FLAC, OGG, Opus | Derived | Copies the stream when the target holds the source codec, else encodes; Original ignores bitrate preferences and refuses unsupported timing; explicit formats copy with Automatic bitrate when possible, otherwise encode |
| `video.subtitles` | SRT, VTT, TXT, Translated SRT | Derived | Speech framework `SpeechAnalyzer` with `SpeechTranscriber` and audio time ranges; language from settings or the system locale; cues split at sentence boundaries, at most 42 characters per line and 2 lines; translation with the Translation framework |
| `video.background` | Remove, Green Screen, Blue Screen, Custom Color, Blur | Derived | Section 8.11 |

Over-limit compression opens the video editor with a preselected range and
compresses its successful outputs through `video.edit`. Historical `video.trim`
batch records decode as `video.edit` without changing their commit records, so
Undo remains available. Internal trimming used by VideoEdits is retained.

### 8.3 Audio

| ID | Presets | Mode | Behavior and acceptance |
| --- | --- | --- | --- |
| `audio.convert` | MP3, M4A (AAC), M4A (ALAC), AAC, WAV, AIFF, FLAC, OGG, Opus, CAF (PCM), CAF (ALAC) | Transform | Bitrates from settings; omit descriptive tags and artwork |
| `audio.compress` | 64, 96, 128, 192 kbps | Transform | Re-encodes in the same lossy format, or AAC in M4A for lossless sources and for MP3 below 128 kbps (ADR 0010) |
| `audio.normalize` | −14 LUFS, −16 LUFS, −23 LUFS | Transform | ITU-R BS.1770-4 integrated loudness; gain only, capped so the 4× oversampled true peak stays at or below −1 dBTP; the notification reports when the cap stopped short of the target |
| `audio.trim` | — (panel) | Transform | Sample-accurate for PCM and lossless; frame-accurate re-encode for lossy; optional linear fade in/out within the kept range |
| `audio.enhance` | — (panel) | Derived | Offline sherpa-onnx CPU speech cleanup (GTCRN, up to 600 s, 16 kHz mono WAV) or stem separation (Spleeter, up to 300 s, two 44.1 kHz stereo WAVs). Section 24.3. |
| `audio.subtitles` | SRT, VTT, TXT, Translated SRT | Derived | Same on-device transcription, translation, settings, and cue rules as video subtitles; no video track required |

Inputs: MP3, AAC, M4A, ALAC, WAV, AIFF/AIFF-C, CAF, FLAC, Ogg Vorbis, Opus
natively; WMA, AC-3, DTS, MP2, WavPack, Monkey's Audio, TTA, AMR, RealAudio,
MKA and other audio the native engine cannot decode through the staged
fallback of section 25.3, whose results are always saved as new files.
WAV input includes RF64 and BW64. Their mandatory first `ds64` chunk supplies
64-bit RIFF and audio lengths and optional oversized-chunk lengths. Chunk
ranges are checked against those lengths and the file before replacement.
The optional size table is capped at 4,096 entries before accumulation.
AVAudioFile supplies native decoding (ADR 0010).
Audio Transform in either output mode stops before writing for extra streams
or chapters that its output cannot preserve and asks for consent as in section
8.2 (ADR 0075). WAV cue and other ancillary chunks, ID3 and FLAC chapters,
chapter markers, non-cover illustrations and additional pictures in ID3,
FLAC picture blocks or Vorbis comments,
synchronized lyrics, encapsulated objects and timing or private payloads, and
additional streams in a multiplexed Ogg file require consent. After
consent, Audio Trim, Audio Enhancement and waveform reading use the first
stream of a multiplexed Ogg file.

Audio transforms omit descriptive tags and ordinary cover art in both
output modes. Metadata capacity does not affect the byte budget. Continue
validating input structure and protecting chapters, synchronized lyrics and
additional attachments. Subtitle exports always keep the source.
The current Float32 audio path requires source format precision that Float32
can represent exactly for lossless conversion, normalization, and trim.
Integer sources above 24-bit and float sources above 32-bit precision are
refused before staging. Lossy targets remain available.

Chained Ogg streams are not supported. Input initialization scans Ogg pages
and rejects a new logical stream after EOS before writing any output. The
original is kept (ADR 0010).

Opus decoding in Ogg, Matroska and WebM applies the OpusHead output gain.
Matroska and WebM use CodecDelay alone for pre-skip. Decoding other Matroska and
WebM audio also drops CodecDelay at the stream start (ADR 0056). Matroska
HE-AAC currently decodes at its SamplingFrequency core rate, and HE-AAC v2
from Matroska fails to decode.

Audio transforms preserve the source speaker layout whenever the output
encoder can represent it. Unsupported layouts fail before writing instead of
downmixing. The current MP3 and Opus implementations accept only mono and
stereo; multichannel Opus requires a future multistream implementation
(ADR 0010). AAC output supports at most six channels; raw ADTS output refuses
quadraphonic layouts. Recognized 3.0 and 5.0 AAC tags, including engine output,
are converted to canonical PCM speaker order. Center-surround AAC 4.0 remains
unsupported by the current codec path and fails before PCM reads (ADR 0010).
Unknown speaker layouts are rejected instead of being interpreted solely from
their channel count.

### 8.4 Folders

| ID | Presets | Mode | Behavior and acceptance |
| --- | --- | --- | --- |
| `folder.removeDuplicates` | — (review under Ask) | Trash | Candidates pass saved filters, then size, SHA-256, and byte equality. Ask opens the keep-one panel; Keep oldest/newest proposes by modification date and moves only redundant verified copies to Trash without a panel. Equal timestamps use normalized path order. Permanent deletion always requires an alert |
| `folder.removeEmpty` | — (confirmation alert) | Trash | Recursive scan followed by the section 5 alert; selected roots are retained. Only `.DS_Store` may be ignored by default; ordinary zero-byte files remain user content |
| `folder.tree` | Copy, Save as .txt, Save as .md | Clipboard, Derived | Unicode box-drawing tree, folders first, natural order, optional folders-only output; global and Tree exclusions combined; symlinks not followed, packages not traversed |
| `folder.rename` | — (panel) | Rename | Edit names or assign a sequence to one folder’s direct children or to multiple selected folders themselves |
| `folder.aiRename` | — | Rename | Section 10 |
| `folder.analyze` | — | Report | One combined report with named roots, aggregate totals, largest files, duplicate/reclaimable and empty summaries. CSV, JSON, HTML, TXT, and Markdown exports are always Derived |
| `folder.compress` | ZIP, 7z, TAR, tar.gz | Derived | libarchive; one archive per selected folder, or one archive for a multi-item selection named after the parent folder |
| `folder.organize` | — (panel) | Rename / Move | Local content-based categorization of loose files with policy approval, optional background watching and batch Undo. Section 20.1. |
| `folder.downloadMedia` | — (panel) | Derived | Download public HTTP(S) video, audio or image galleries into the selected folder via bundled `yt-dlp` / `gallery-dl`. Sections 22.1 and 24.1. |

**Rename.** Right-clicking an empty area in a Finder folder and choosing
**MacEase ▸ Rename…** targets that folder. Determine the scope from the
original selection before excluding missing or ineligible items. A single
folder lists direct files by default.
**Files & Subfolders** includes immediate subfolders. Filter by file kind or
extension. Multiple selections rename only eligible selected folders, even if
just one survives. Skip hidden entries, symlinks, packages, split archives and
excluded paths. **Refresh** rebuilds the inventory. Sort in either direction
by natural name, creation date, modification date or size.

**Edit Name** retains prefix, suffix, find/replace, numbering and creation
or EXIF date rules. Separate sequence modes replace stems with numbers
(start 0–999,999, step 1–1,000, no padding, automatic padding or 2–10 digits)
or letters (a…z, aa… or uppercase). Allow a prefix and separator. Preserve
file extensions, including compound archive extensions. Preview current and
proposed names and count changes, unchanged items, exclusions and conflicts.
Disable Rename for stale or invalid previews, conflicts and empty changes.

Reject selections that rename both a folder and one of its descendants.
For sequences, submit only changed entries. Group dependent moves by parent
directory and check source stamps, parent identities and occupied destinations
under file coordination. Move chains from the free end and break cycles through
a unique sibling name. Before moving any group, including cycles, require
persistent object IDs and exclusive rename support on its volume (as on APFS).
Reject even acyclic sequences on exFAT and FAT32 without these capabilities.
Use exclusive moves throughout. Publish the rename
intent before the first move, reverse completed steps on error, and save the
intent ID with the batch before clearing the journal. On launch, reverse any
intent absent from the saved snapshot. Retry unresolved recovery before the
next commit in the same session. Block unsafe commits but allow normal Quit
with the intent intact. Undo uses the same machinery and skips an entire
dependent group if a source changed or an original name is taken. A failed
Undo rolls back its moves and reports the error for each entry, keeping
the batch retryable. For older records without parent identities, infer a
dependency only when one entry uses another entry's source name. Independent
case-only changes use ordinary Undo (sections 3.5 and 3.6, ADR 0117).

**Folder filters and exclusions.** Duplicate filters include minimum bytes,
ignore-empty, optional filename match, and optional modification-time match.
Name matching is case-insensitive; time matching uses modification timestamps
at whole-second resolution. Filters reduce candidates and never replace hash
and byte comparison. At least one copy per verified group is always retained.
There is no size-only or head-hash deletion mode and no Delete All choice.

Global scan exclusions and per-Tree, per-Analyze, per-Rename, per-Duplicates,
and per-Empty exclusions cover folder names, file names, and extensions.
Rules split on newline or semicolon and trim whitespace. Foundation lowercase
normalizes names and patterns before Darwin `fnmatch` with flags zero, matching
basenames rather than paths. Shell patterns support `*`, `?`, bracket classes,
and backslash escaping; wildcards may match a leading dot. Extension rules
remove one optional leading dot and match the last extension. Each feature
combines its rules with global rules. Legacy excluded folder names remain
case-insensitive literal names, including names containing glob metacharacters.
An excluded selected root or ancestor also prevents traversal.
Defaults exclude `.git`, `node_modules`, and `.Trash`.
Rules are visible, resettable, and previewable in Settings. Symlinks and packages
remain traversal boundaries. Excluded or unreadable children never prove an
ancestor empty or authorize its removal.

Analyze normalizes selected roots, removes duplicates and nested roots, and
counts each filesystem file identity once. The report retains the requested
root labels and identifies aliases or overlaps. CSV uses UTF-8 BOM and RFC 4180
quoting, with spreadsheet-formula protection for filenames. JSON, HTML, TXT,
and Markdown use UTF-8 without BOM. HTML escapes filenames and contains no
active content or network references. Report saves never overwrite, refuse a
taken name in the save panel (section 3.5) and remain undoable.

### 8.5 Archives

| ID | Presets | Mode | Behavior and acceptance |
| --- | --- | --- | --- |
| `archive.hatchExtract` | — | Durable in-place (Derived for CP932) | Progressive in-place extraction of local ZIP, 7z, TAR, `tar.gz`/`tgz` and `.NNN` split volumes via `macease-hatchzip` with Pause/Resume and no Undo; CP932 archives route to native Derived extraction (below). |
| `archive.extract` | — | Derived | The Finder menu is RAR-only; legacy internal requests retain their existing decoder coverage. RAR (read only) uses libarchive into a fresh collision-safe folder named after the archive stem, including when the archive has a single top-level folder; extraction flags `SECURE_NODOTDOT` and `SECURE_SYMLINKS`, absolute and `..` entry names refused before writing, `__MACOSX` skipped, quarantine copied from the archive, output capped at the larger of 1 GiB and 1000× the archive (ADR 0010); encrypted entries open the Password panel |
| `archive.browse` | — | Report / Derived export | One ZIP; hierarchical listing, name/path search, selected-file preview and explicit selective save; section 8.14 |

Ordinary extraction and archive output verification enable the ZIP, TAR, 7z,
RAR and RAR5 formats explicitly, plus raw streams after a supported filter for
single compressed files. Unfiltered raw input, plain text and images are
refused as "This file isn’t a supported archive or compressed file." LZ4,
LZOP, LRZIP and GRZIP signatures are refused rather than published as a raw
payload. TAR with zstd remains readable. A ZIP inside another compression
layer is refused with "ZIP archives wrapped in another compression format
can’t be extracted. Decompress the outer layer first." These rules do not
change Finder menu eligibility.

**Entry names.** UTF-8 always wins: libarchive's UTF-8 pathname, a ZIP Unicode
path field whose CRC matches, and raw bytes that are valid UTF-8, even when
they are also valid CP932. Other names are decoded by one archive-wide choice
(ADR 0083). When any of the user's preferred languages has the language code
`ja` (region or script subtags allowed, not necessarily first; `en-JP` does
not count), names are decoded as Windows CP932 if every non-UTF-8 name in the
archive passes a strict check: valid lead and trail bytes, an assigned code
point, Foundation's decoding, and no private-use characters or controls other
than tab, line feed and carriage return. Otherwise ZIP decodes every non-UTF-8
name as CP437, never mixing the two; TAR refuses non-UTF-8 names with "This
archive uses a text encoding for file names that MacEase can’t read.", so
different names cannot collapse into the same replacement-character name.
Windows-1252, Latin-1, EUC-JP and other encodings are never guessed. Link
targets use the same choice. The language preference is read once at each
operation, reader or browser-session boundary and passed down; a Browse
Contents session keeps its choice for listing, preview and export. ZIP
extraction checks every name before writing anything; TAR, 7z and RAR decode
per entry, and any failure discards the staged output. ZIP name fields are
checked for embedded NUL before conversion. Path checks are unchanged:
absolute and parent-traversing names are refused, and the extractor applies
no extra Unicode normalization.

**HatchZip extraction.** `archive.hatchExtract` appears as **Extract with HatchZip**
for ZIP, 7z, TAR, tar.gz/tgz and recognized
`.zip.NNN`, `.7z.NNN`, `.tar.gz.NNN` volumes. Bare numeric extensions are not
classified as archives. The host normalizes and deduplicates selected volumes;
the helper checks each complete set and
its contents before mutation; non-first volumes need not contain a format header.
The ordinary extraction menu is absent for these and standard gzip/bzip2/xz files.
ZIP Browse Contents remains independent and non-destructive.

The app bundles a pinned Rust helper using `hatchzip-core`, with UnRAR disabled.
Requests and events use structured local pipes; archive passwords are not stored
or placed in arguments/logs. Extraction starts immediately without confirmation
or an original-preserving option, except for the legacy-name route below.
Preflight verifies the complete archive, free
space, archive paths, expansion limits and all volumes before destructive work.
Hard-linked inputs, unsupported File Provider/network locations and untrusted
recovery records fail before mutation. Existing outputs are never replaced.

Assign each planned extraction a session UUID before execution. Resume keeps
the saved UUID. Activity excludes every active UUID from Resume, even if a
concurrent job refreshes the list after the helper writes its manifest.
Private durable sessions preserve archive/output identities, captured quarantine,
and checkpoints. Quarantine must reach each output before its source bytes are
released. Pausing or crashing preserves the sole remaining copies; Activity and
app relaunch expose Resume. Resume only trusts MacEase-owned session records.
History cleanup does not remove incomplete sessions, and completed extractions
have no Undo action. Upstream restore is not presented as original-file recovery.
The source and output stay on the same volume; snapshot-held blocks and
unsupported hole punching may limit actual reclaimed space.

**Legacy-name route.** A new HatchZip request first inspects every name: ZIP
reads the central directory and bounded link payloads, never file bodies; TAR
reads every header, inflating gzip as it goes. Inspection is limited to
100,000 entries, 32 MiB of name, extra-field and comment bytes, path depth 256,
link payloads of 64 KiB, the extraction expansion limit and 10 seconds, with
cancellation; exceeding a limit refuses with "Couldn’t inspect “…”: it reached
…. Use another archive app or create a smaller archive. The original was not
changed.", naming the limit. A compressed TAR is the exception, because its
names can only be read by inflating it: when the limit is reached and every
name seen so far was UTF-8, extraction proceeds on the helper route as before
(names after the limit are not checked first); when a CP932 name was already
seen with Japanese preferred, it proceeds on the native route, where a later
undecodable name fails the extraction with staging removed and the archive
kept. The inspection itself writes nothing to disk. When the archive-wide
choice above selects CP932, the native
extractor runs instead of the helper: staged extraction, the collision-safe
Derived commit, quarantine, verification and history, keeping the archive in
both save modes with Undo removing only the output. Every native extraction,
on this route and for RAR and explicit native extraction alike, refuses an
archive in which two entries would become the same file on the destination
volume: identical decoded names, names that differ only by case on a
case-insensitive volume, or names that differ only by Unicode normalisation.
Each path is checked against what the extraction already wrote in its
staging directory (by path and by file identity); a collision fails the
extraction with "Couldn’t extract “…”: entries “…” and “…” have the same name
on this disk. …", staging is removed and nothing reaches the destination.
libarchive's own no-overwrite option is not relied on, because it skips the
second entry and reports success. Regular encrypted ZIPs
(ZipCrypto, WinZip AES-128, -192 and -256) use the typed password, ZIP64 has
no separate size cutoff, and the expansion limit of section 8.5 applies.
Activity shows Stop, which cancels and removes staging, rather than Pause.
Split volumes, unsupported ZIP compression methods (including Deflate64),
strong encryption, backslash separators, encrypted ZIP links and link
compression other than stored, deflate or LZMA refuse before any change with
"Couldn’t extract “…”: CP932 file names cannot be combined with …. Re-create
it as a single ZIP with UTF-8 file names and Deflate compression, or use
another archive app. The original was not changed." All other archives, including
CP437 ZIPs, keep the helper route and its in-place behaviour. TAR whose names
are neither UTF-8 nor accepted CP932 refuses before any change. Before
starting the helper, a new session saves a private versioned proof of the
inspected input, the language snapshot and the route. A paused session
resumes on the route it started with, without inspection, whether or not it
has a proof and even if the preferred languages changed, so partly consumed
input stays reachable and names do not change partway. The helper itself is
unchanged.

### 8.6 PDFs

| ID | Presets | Mode | Behavior and acceptance |
| --- | --- | --- | --- |
| `pdf.editPages` | — (panel, one PDF) | Transform | Reorder and delete pages with native preview, session Undo/Redo and surviving annotation/form/outline/link verification (section 20.2). |
| `pdf.merge` | — (Page order panel when needed) | Derived | One PDF, initially in natural filename order, with page ordering before processing |
| `pdf.toImages` | PNG, JPEG, TIFF | Derived | 144 dpi from Settings; pages-folder layout by default, optional loose pages with section 3.5 names. Whole output is staged and verified before commit; loose outputs commit without overwrites and retain per-file Undo after partial commit or cancellation |
| `pdf.toText` | — | Derived | `PDFDocument.string`, pages separated by form feed; scanned PDFs fall back to Vision OCR per page |
| `pdf.compress` | — | Transform | PDFKit write options `saveImagesAsJPEGOption` and `optimizeImagesForScreenOption`; kept only when smaller than the input |
| `pdf.rotate` | 90° right, 90° left, 180° | Transform | All pages |
| `pdf.extractPages` | — (panel) | Derived | Selected pages to a new PDF |
| `pdf.split` | — | Derived | One PDF per page in a folder |
| `pdf.aiRename` | — | Rename | Section 10 |
| `pdf.password` | — (panel, one PDF) | Transform | Confirm a new password, or remove an existing password and restrictions. Ask for the current password only if the document is locked |
| `pdf.watermark` | — (one-line text panel) | Transform | Place diagonal, translucent gray text sized to each page |
| `pdf.pageNumbers` | Bottom Center, Bottom Right | Transform | Start at 1 in each PDF and place numbers in the visual bottom margin of the crop box, accounting for page rotation |

Quick Look already previews PDFs on macOS, so there is no preview operation.

TIFF export writes every rasterized page into `stem.tiff`, using the saved
PDF image DPI regardless of the PNG/JPEG folder-layout setting. It retains
the source in both output modes and verifies the encoded page count.
Aggregate page raster storage is capped at 250 MB, including row alignment
and per-page overhead, before any rendering allocation or output write.
This bounded guard reuses PDFKit and ImageIO instead of adding a TIFF library.

Apart from Add or Remove Password, locked PDFs are refused. Unlocked encrypted PDFs support Derived operations
when their permissions allow them: page images require printing; text, merge,
page extraction and split require copying. Compress, rotate, watermark and page numbering refuse
encrypted inputs in either output mode because the writers cannot preserve
protection (ADR 0010).

Add or Remove Password accepts 1–32 printable ASCII characters for a new
password. PDFKit writes standard PDF encryption using 128-bit RC4
(`/V 2`, `/R 3`); the panel says so and names Encrypt or Decrypt… for stronger
protection. A wrong current password leaves the panel open and writes
nothing. Passwords are kept out of request URLs, logs, history and Activity.
Password removal, watermarks and page numbering retain selectable text,
annotations, form values, outlines and links. Watermarks and page numbers are
written as vector text.

### 8.7 Text

| ID | Presets | Mode | Behavior and acceptance |
| --- | --- | --- | --- |
| `text.encoding` | UTF-8, UTF-8 with BOM, UTF-16, Shift_JIS | Transform | Input detection order: BOM, strict UTF-8, CP932, EUC-JP; ambiguous input asks in a panel; Shift_JIS means CP932 (`kCFStringEncodingDOSJapanese`) with the unmappable policy from settings |
| `text.lineEndings` | LF, CRLF | Transform | Mixed endings are normalized |
| `text.lines` | Sort, Remove Duplicates, Remove Empty Lines, Trim Trailing Whitespace | Transform | Keeps encoding, BOM, line-ending style and final-newline state; mixed input uses its first ending; numeric sort is locale-independent and deterministic; duplicates keep their first occurrence; whitespace-only lines are empty; an empty result is valid |
| `text.compare` | — | Derived | Compare exactly two text files. Save a unified diff with three context lines as `<first stem> vs <second stem>.diff` next to the first file. The patch applies to the first file and preserves the input bytes. Identical files produce a result message and no file |
| `text.convert` | Source-appropriate TXT, CSV, JSON, XML, HTML, Markdown, PDF, property list, YAML, TOML, SRT, WebVTT targets (section 8.13) | Derived | CSV per RFC 4180 with delimiter detection among comma, semicolon, tab, and pipe, first row as header, strings unless type inference is on; XML→JSON maps attributes to `@name`, text to `#text`, repeated siblings to arrays; INI sections become objects and `;` and `#` start comments; JSON→CSV requires an array of flat objects and fails otherwise with the offending path |
| `text.json` | Pretty print, Minify, Sort keys | Transform | Flat Pretty Print, Minify, Sort Keys leaves for JSON only. Deterministic sort options below; invalid JSON fails with line and column |

Encoding and line-ending transforms read 64 KiB chunks and write directly to
staging. Detection validates the complete input without mapping user files.
Incomplete multibyte characters and CRLF pairs carry across chunk boundaries;
BOM precedence, byte order, legacy ambiguity, replacement policies and unchanged
skips remain intact. Output text verification also decodes in chunks.
Shift_JIS preserves whole-character replacement behavior by retaining the final
grapheme. A single grapheme larger than 1 MiB in UTF-8 is refused explicitly
before it can accumulate without bound. This is not a total-file limit;
UTF-8 and UTF-16 output do not need this grapheme limit (ADR 0021).

`document.convert` offers PDF for all supported documents, TXT for all
except XLSX, and PNG, JPEG, SVG, Markdown and HTML for DOCX and PPTX.
XLSX also supports CSV and TSV. Mixed selections offer the intersection of
the supported targets. PDF yields one file per input. Images yield one
file per page or slide. CSV and TSV yield one file per worksheet.
`plist.convert` exports binary or XML property lists to JSON. Both always use
Derived commits, including when Replace is selected. HTML retains decoded
source TXT and additionally offers **TXT (Rendered)** and **PDF**. New leaves
run immediately without option panels. See ADR 0014.

**Office exports.** Use the bundled SwiftOffice command for PPTX, XLSX
and the image, Markdown and HTML outputs of DOCX (ADR 0128). Stop when
the helper input contains hidden slides, hidden sheets, hidden or
zero-sized rows or columns, or detected number formats that suppress
values, such as `;;;`. Other styling can still obscure visible cell values.
Limit a workbook to 256 sheets and its combined CSV or TSV exports to 32 MiB.
Reject hidden content and tracked deletions in the document paths that
could expose them. Explain how to export a reviewed copy. Report missing
tools, unreadable files and resource limits separately. Warn about
static slides and formatting differences. CSV and TSV carry values only.
Text that resembles a formula may receive a protective apostrophe.
Validate the input once and pass the same bytes to the helper in staging.
Limit a presentation to 64 MiB, 1,024 ZIP entries and 256 slides. Allow
96 MiB of expanded media under `ppt/media/` and 32 MiB of other parts.
Stop the helper after 120 seconds without progress or if sampled resident
memory exceeds 1 GiB. For PPTX to PDF, require an unencrypted PDF with
one page per slide and a finite, nonempty media box on every page.

**Text documents.** DOCX, ODT, RTF and RTFD exports to PDF or TXT use AppKit attributed strings.
PDF lays out the imported text
and supported attachments on US Letter pages with 54 pt margins. This is basic
rich-text reflow, not Office layout reproduction. Original page breaks, fields,
revisions, comments, and complex tables can differ. TXT contains only the
imported string. Every document export reports these fidelity limits.

**DOCX pictures.** AppKit's DOCX import drops every picture, so DOCX to PDF restores them from
the package (ADR 0109). The main part is found through `_rels/.rels`, or is
`word/document.xml` when undeclared, as AppKit assumes; body
pictures are DrawingML `a:blip` (`r:embed`) and VML `v:imagedata`, with
`mc:Fallback` content skipped. Each is placed inline in its paragraph at the
character offset given by the preceding run text, matched to the imported
paragraph by text; when the offset or paragraph cannot be verified, the
picture goes to the end of the nearest matched paragraph. Floating pictures
are placed inline at their anchor. The picture is shown at its `wp:extent`
size (VML: its CSS width and height; otherwise 96 pixels per inch), scaled
down to fit 504 × 684 pt, and downsampled to two pixels per point. A
DrawingML crop (`a:srcRect` `l`, `t`, `r`, `b`, in thousandths of a percent;
negative values, which pad, count as zero) is cut from the source, after its
EXIF orientation, before downsampling, and only the visible region is kept
and fills the picture's box. The picture's own `a:xfrm` rotation (`rot`,
clockwise, in 60,000ths of a degree, any angle) and `flipH` and `flipV` are
applied when drawing: flip first, then turn, about the picture's centre.
Word stores the unturned size in `wp:extent` and `a:ext` and records the
turn's overhang in `wp:effectExtent`; the picture is drawn at `wp:extent` and
the line reserves the turned picture's bounding box, which is also what
must fit 504 × 684 pt. Pictures in a Word group (`wpg:wgp`) each take their
own `a:ext`, scaled by the group's `wp:extent` over its `a:chExt`, and are
placed inline one after another in document order; the group's own
rotation and the children's offsets are not applied. Pictures are drawn
at two pixels per point (144 ppi) or their source resolution if lower. An
opaque JPEG that needs no crop, EXIF turn or downsampling is embedded
unchanged; other opaque JPEG and HEIC pictures are re-encoded as JPEG at
quality 0.85 and other formats as PNG. Alt text (`wp:docPr` `descr`) is not
carried and the PDF is untagged. ImageIO decodes PNG,
JPEG, GIF, TIFF, BMP and HEIC; only the first frame is kept. Pictures are
not kept when their relationship is missing, external or not an image
relationship, the target leaves the package, the part is absent, ImageIO
cannot decode it (EMF and WMF), its full decode exceeds the frame memory
budget, the document's kept pictures would exceed a shared budget of a
quarter of the frame memory budget (each charged at its downsampled size,
reserved before decoding), the pictures alone would certainly exceed the
256-page PDF limit, or it follows the first 1,024 pictures; the result then
carries a warning with that count and the conversion still succeeds.
References to the same target at the same size share one decoded copy. The
page check is a lower bound: the pictures' total area must fit 256 text
areas, and pictures wider than half the text width, one per line, must
stack into 256 pages. A document that still exceeds the page limit after
layout falls back to the plain import as below. Restoring pictures never fails
a conversion: on any other error, such as unreadable package XML or a
missing main part, the PDF is written from the plain import and every entry
under `word/media/` is counted as not kept. External targets are never
fetched. Pictures in headers, footers, charts and SmartArt are not kept and
not counted, because AppKit omits those parts entirely. TXT and documents
without pictures are unchanged. ODT `draw:image` and RTF `\pict` pictures
are dropped by AppKit as well and are not restored. Ordinary
files are capped at 8 MiB before import; ZIP document contents and RTFD packages
are capped at 32 MiB and 1,024 entries. DOCX alone, so that original phone
photos fit, is capped at 64 MiB before import, and its entries under
`word/media/` may expand to 96 MiB together, besides the 32 MiB for all
other parts and within the same 1,024 entries. Validation expands every
entry once to measure it but keeps only the non-media parts; each picture
is read again when it is placed, one at a time, through the ZIP central
directory and no larger than its measured size. Peak memory for a DOCX to
PDF conversion is therefore bounded by the 64 MiB file, 32 MiB of parts,
one picture's bytes (at most 96 MiB), the kept pictures' shared budget and
one picture's decode within the frame memory budget, plus AppKit's import
and the PDF being written. RTFD traversal is limited to 64 levels.
Packages reject links and special files; ZIP entries must use safe relative paths.
Imported text is capped at 1,000,000 UTF-16 units and PDF at 256 pages.

HTML uses an ephemeral WKWebView with page JavaScript disabled. Content rules
and response Content Security Policy block external and data-URL loads;
a bounded custom scheme serves only static files
inside the source's parent directory after resolving symbolic links. Arbitrary
file URLs, embedded pages, and navigation are unavailable. Static resources
are limited to CSS, images, and fonts, 256 requests, 8 MiB per file, and 32 MiB
total. Rendering times out after 20 seconds. PDF uses one continuous WebKit page,
not print pagination; each edge is at most 20,000 points and total area at most
16,000,000 square points. Oversized layouts fail before PDF allocation. Rendered
TXT uses visible body text. Exports report the offline and pagination limits.

Property list conversion uses Foundation serialization and the existing strict
JSON parser. Dates use `{"$maceaseType":"date","value":"<UTC ISO-8601 milliseconds>"}`;
binary payloads use `{"$maceaseType":"data","value":"<canonical base64>"}`.
A property-list dictionary containing `$maceaseType` is escaped as
`{"$maceaseType":"dictionary","value":<original dictionary>}`. Other ambiguous
reserved-tag objects fail. Booleans remain distinct from numbers. Integers must
fit signed 64-bit storage; real numbers must be finite and retain their decimal
value when written as a Double. JSON null, duplicate keys, unsupported precision,
and dates that cannot retain milliseconds fail. XML output refuses fractional
dates that Foundation would truncate. Keys in emitted JSON are sorted by Unicode
scalar order. Input and output are capped at 8 MiB, traversal at 64 levels and
100,000 values; JSON depth is checked before parsing. XML input is checked for
duplicate keys in every dictionary before Foundation decoding. This event pass
never resolves external entities and refuses entity declarations. After
Foundation decoding, traversal charges expanded scalar and key bytes for every
occurrence, including shared binary-plist references, against the 8 MiB cap.
Base64 expansion is charged before encoding binary payloads. The existing
bounded JSON serializer enforces the output cap while writing, including the
final newline (ADR 0022). Foundation owns plist
decoding, so these bounds do not promise a strict peak allocation ceiling inside
the framework. Conversion reports that comments, order, and formatting are lost.

Markdown renders to HTML or PDF with cmark-gfm: CommonMark plus the GFM table,
strikethrough, autolink, tag filter, task list, and footnote extensions. Safe
mode omits raw HTML, including scripts, and unsafe link schemes such as
`javascript:`; every Markdown export reports this limit. HTML output is a UTF-8
document titled with the file stem and has no styling. PDF passes that HTML
through the restricted WebKit path above, with its offline and pagination
limits. Markdown input is capped at 1 MiB because deeply nested blocks allocate
far more memory than their source size; rendered HTML is capped at 8 MiB.

YAML and TOML convert to and from JSON through the typed JSON model. YAML input
uses the YAML 1.2 core schema, so `yes`, `on`, and dates stay strings. Integers
keep their decimal digits, hexadecimal and octal forms become decimal, and
floats must be finite. A libyaml event pass rejects more than 64 levels or
100,000 values, counting the size and depth of every alias expansion, before
Yams composes the document. The same pass caps expanded scalar and key UTF-8
bytes at the 8 MiB input limit, charging them again for every alias reference.
YAML-to-JSON output, including its final newline, is capped at 8 MiB while
writing. JSON strings are escaped in bounded chunks, with cancellation checks
between chunks and values (ADR 0018). Mapping keys must be strings; merge keys (`<<`) and
explicit tags other than the core types fail with their path. Duplicate keys
name the key; multi-document streams fail. JSON to YAML keeps key order and
quotes strings that YAML 1.1 or 1.2 readers could retype. TOML input and JSON
input for TOML output retain a 1 MiB resource limit. TOML input accepts the
TOML 1.1 syntax implemented by toml++, including multiline inline tables,
minute-precision times and additional string escapes (ADR 0093). The owned C
bridge uses toml++ RAII to release tables, descendants, and results on success
and failure.
TOML dates and times become their RFC 3339 text as JSON
strings: offset date-times end in `Z` or `±hh:mm`, local forms have no offset,
and fractional seconds keep up to nine digits. JSON strings never become TOML
dates. TOML infinities and NaN fail. The existing conservative NUL refusal
remains for compatibility, although the bridge passes explicit byte lengths.
TOML input containing a NUL character or a `\u0000` or `\U00000000` spelling
anywhere, including comments, fails. Decoded NUL in a TOML key or value also
fails, including the TOML 1.1 `\x00` escape. JSON to TOML requires an object root,
refuses null, duplicate keys, integers outside signed 64-bit range, and reals
that lose decimal precision as a Double or exceed the Foundation `Decimal`
range, such as `1e300`, and writes keys in toml++ order. Both directions reuse
the plist depth and value limits and write deterministic output. YAML and TOML
outputs are reparsed, refusing any change in values.
Generated TOML uses the 8 MiB output limit during this reparse; user TOML and
JSON input for TOML output retain their separate 1 MiB limit.

SRT and WebVTT conversion reuses the subtitle cue model and writers, preserving
millisecond timing, overlapping cues, and multiline text. Inputs accept UTF-8 BOM
and CRLF. WebVTT also accepts minute-only timestamps. The bounded plain-text
subset refuses cue settings, identifiers other than sequential SRT numbers,
NOTE/STYLE/REGION blocks, markup, and decoded text that would become SRT markup.
The error names the unsupported feature rather than silently dropping styling.
Inputs are capped at 8 MiB, 100,000 cues, 65,536 characters per line, and 9,999
hours per timestamp.

**Text semantics.** Derive-to-TXT copies decoded content without interpreting
Markdown, HTML, scripts, or source code. It always preserves the source, uses
`stem.txt`, and writes UTF-8 without BOM. TXT/text aliases have no redundant
TXT conversion leaf. Encoding and line-ending actions apply to every classified
text extension, including mixed text formats. Undecodable or ambiguous inputs
require the existing encoding flow rather than a silent UTF-8 guess.

JSON Sort Keys supports ordinal Unicode-scalar, case-insensitive, and natural
comparison, ascending or descending, recursive or root-only scope, and an
ordered pinned-key list. Pinning is case-insensitive and precedes other keys.
Comparators use ordinal tie-breaking for deterministic output. Optional
primitive-array sorting uses serialized JSON values as lexical keys, not numeric
order, and defaults off because ordering changes meaning. Object-containing
arrays retain their order. Formatting preserves values, including numeric
precision, and retains the selected indentation policy. Strict JSON remains
the input contract; comments and trailing commas are not silently discarded.

File formatting uses a shared strict scanner and bounded UTF-8 chunks.
Pretty Print and Minify write directly to staged output. Sort Keys stores
value spans and container records in private temporary files, sorts bounded
reference batches, and merges them on disk. The existing depth limit, numeric
lexemes, duplicate members and ordering semantics remain unchanged. Temporary
files are removed on completion or failure. Case-insensitive comparison and
pin matching fold scalar-aligned chunks to disk. Natural comparison uses
file-backed UTF-16 spans and pinned ICU collation with bounded caches,
preserving Foundation's existing comparison shell and scalar tie-breaking.
Collation elements, numeric runs and canonical-ordering state spill to private
temporary files rather than retaining complete keys (ADR 0032).
Long common combining prefixes use content-based ordering. Foundation can
return inconsistent results for identical text in different internal string
representations; those unstable results are not an ordering contract. The
bounded comparator agrees with Foundation given complete UTF-16 storage.

OCR files share the encoding writer. UTF-8, UTF-8 BOM, UTF-16 LE BOM, and
Shift_JIS/CP932 are available. A custom substitute must be nonempty, one Unicode
scalar, and encodable in CP932. Invalid substitutes fail inline validation.
Unmappable characters follow the saved fail, replacement, or numeric-reference
policy, with visible warnings for any substitution. Clipboard and Show outputs
keep the native Unicode text. Empty OCR or transcription produces no file and
a visible reason. Audio/video subtitle outputs use `stem.srt`, `.vtt`, or `.txt`.

### 8.9 All files

| ID | Presets | Mode | Behavior and acceptance |
| --- | --- | --- | --- |
| `any.share` | — (panel, 1–20 files) | Read-only session | Temporary 15-minute private-LAN HTTP server with a 32-byte random token and QR code; section 24.2. |
| `any.findRelated` | — (panel, one file) | Report | Read-only folder scan for byte-exact matches and visually similar images (Vision distance ≤ 0.5); section 24.4. |
| `any.protect` | — (panel, one file) | Derived | Standard `age` v1 scrypt passphrase encryption or decryption via `macease-age`, verified before commit; section 24.4. |
| `any.checksum` | SHA-256, MD5, SHA-1, SHA-512 | Clipboard and Report | One line per file `hash  name`; Text result panel for more than one file |
| `any.base64` | Encode, Decode | Derived | Encode appends `.b64`; decode removes a trailing `.b64` or `.base64`, otherwise appends `.decoded`; ASCII whitespace is ignored while decoding; malformed input fails without an output; decode never replaces its source |

### 8.10 Target-size compression

Reuse prepared pixels within a single WebP, AVIF or JPEG XL still-image
quality search. Finish an AVIF search when no distinct integer quality
remains between the fitting and oversize bounds.


- Targets are in bytes. Preset limits are stored in decimal bytes and the target
  is `limit × 0.97`. Custom input is decimal megabytes.
- **Images (quality formats).** Binary search on quality between the format's
  minimum and maximum (at most 8 encodes). If the minimum quality is still too
  large and downscale is allowed, reduce dimensions by 10% steps and repeat.
- **PNG.** For a static 8-bit RGB image, first try bounded balanced lossless
  compression, then a balanced 256-color candidate at the original dimensions.
  If it exceeds the target and downscaling is allowed, retain 256 colors and
  estimate a smaller area from the measured payload size after subtracting
  fixed PNG overhead, with 5% headroom in the target.
  Correct from each measured result for at most three scaled attempts. Balance
  natural colors, useful resolution and latency rather than exhausting maximum
  compression and severe palette reductions at every resolution (ADR 0049).
  Check candidate fidelity in uniformly spaced native-resolution windows before
  accepting palette reduction: mean luma SSIM must reach 0.97 on both black
  and white composites, and each window's mean Oklab chroma error must not
  exceed 0.02. Inspect at most 8 × 8 Gaussian 11 × 11 windows without another
  full-frame decode. An inadequate palette switches that item to balanced
  lossless RGB/RGBA at the current and subsequent scales, using the same
  measured-size rule and correction bound. Preserve color and alpha rather
  than accepting visible hue patches; report the actual palette/dimension
  changes. Existing independent full-image quality tests remain unchanged.
  When downscaling is forbidden, keep the original dimensions and retain the
  existing bounded 256-, 128- and 64-color search, including strong compression
  fallback and the same palette quality checks. A target whose palette fails
  those checks fails explicitly. Do not duplicate that search with oversized
  planning probes. Non-target PNG presets use balanced native effort with
  unchanged selected palettes and decoded pixels; encoded size can increase
  slightly, subject to the existing output-not-smaller check.
  Greater precision, HDR,
  non-RGB color spaces and animation retain their existing preservation paths.
  Conversion remains balanced lossless, without palette reduction; standalone
  optimization retains its never-larger contract. Measure oversized planning
  candidates within the existing working and encoded-output limits, release
  each before the next scale, and accept only verified outputs within the exact
  requested byte limit. Bounded exhaustion reports target failure without
  repeating the search solely for a minimum-size estimate. Share exact pixels
  where supported and derive factual reduction reports from accepted results.
  PNG filter, palette and compressed workspaces use scoped mappings; output
  views retain their complete owners until release.
- **GIF.** Reduce fps, then width, then colors.
- **Video.** A generic byte target already met by the source skips without
  fallback conversion after the external-reference check. Platform presets
  still enforce their format and geometry limits.
  Otherwise plan in order. Accept the first remux or audio-only encode that fits.
  1. Remux (container change only). For native AVC or HEVC, skip this and
     step 2 if confirmed visible video samples alone fill the target.
  2. Re-encode audio only (AAC 128 kbps, then 96, then 64). Skip the remaining
     audio-only attempts if the measured video payload in a completed native
     remux already fills the target. Keep the search when the size is unknown.
  3. Re-encode video at the bitrate `(target × 8 / duration) − audio bitrate − 2% container overhead`.
     Reserve up to 20% of the remaining budget for sound, with a 64 kbps
     floor. Cap that share to preserve the highest resolution step that
     would fit with 64 kbps audio. Copy compatible native audio when its
     measured payload fits.
     Otherwise choose AAC up to 256 kbps or Opus up to 192 kbps. Without
     a byte cap, preserve compatible audio or use those maximum rates.
     If the destination cannot copy the audio timing, retry with encoded
     audio. Extract Original Audio still requires a compatible copy.
  4. Stop when the result uses 92–100% of the target. Otherwise correct the
     bitrate proportionally toward 96%. If neither attempt hits that band
     but one fits, use the two measurements for at most one more encode.
     Skip it if size did not increase with bitrate or the estimate lies
     more than one measured step beyond the tested rates. Keep the largest
     verified result within the limit, including on a disk-full retry.
  5. If the required video bitrate falls below 0.04 bits per pixel per frame, or
     the corrected encode still misses, and downscale is allowed, step
     resolution down (2160p, 1440p, 1080p, 720p, 480p) and fps to at most 30,
     then plan again (ADR 0010).
- **Audio.** Choose the bitrate from target and duration among the format's
  supported bitrates. Skip an already fitting file after checking external
  references. If the first encode overshoots, estimate the next rate from
  the measured size and bisect the remaining candidates. Keep the highest
  tested rate that fits. Keep it if a later attempt runs out of disk space.
  Cancellation and other failures still propagate. Variable-rate output
  need not be monotonic.
- An item that cannot reach the target fails and keeps the original. Report
  the smallest measured candidate when available; exhausted bounded static-PNG
  searches instead explain that the current settings did not reach the target
  and suggest increasing it, without claiming an unmeasured minimum.
- Accepted output: at most the target and at least 92% of the target on the
  fixtures, except when step 1 or 2 already lands below, and for AVIF and HEIC,
  whose quality steps are coarser than that band (ADR 0010).

### 8.11 Video background removal

- Mask source: Vision `GeneratePersonSegmentationRequest` (quality `.balanced`)
  for the Person mode, which is the default for video; Vision
  `GenerateForegroundInstanceMaskRequest` for the Subject mode, keeping the
  instance with the highest mask overlap with the previous frame.
- Temporal smoothing: exponential moving average of the mask with α = 0.6, then
  a 3 px feather.
- Outputs: transparent HEVC with alpha in MOV (default), ProRes 4444 in MOV,
  VP9 with alpha in WebM (BlockAdditions); or green, blue, custom color or
  blurred background in MP4 with H.264 or HEVC.
- Output name: `stem_background.<ext>`, always Derived.

### 8.12 HDR and SDR conversion

Image and Video > Convert contain **SDR**, meaning HDR to SDR. It opens no
extra options window. Both honor the output-mode switch,
while unsupported preservation requirements still refuse Replace.

| Operation | Menu leaf | Mode |
| --- | --- | --- |
| `image.hdrToSDR` | Image > Convert > SDR | Transform |
| `video.hdrToSDR` | Video > Convert > SDR | Transform |

**Detection.** The host inspects decoded transfer functions, color primaries,
auxiliary gain maps and calibration, and available mastering or content-light
metadata. Recognized inputs include Apple capture gain maps, ISO 21496-1 gain
maps, PQ/HLG HEIC, AVIF, and JPEG XL, and HEVC HLG/PQ video including the
supported Dolby Vision 8.4 base layer. Bit depth, a wide-gamut profile, a file
extension, or mastering metadata alone does not prove genuine HDR. Capture
provenance and signalled HDR are distinguished from known SDR-expanded content.
Unknown provenance is reported as unknown, never asserted to be captured HDR.

SDR conversion applies only to HDR content. Finder Sync can identify only
potentially HDR-capable extensions, not the transfer function or capture origin.
It offers the candidate SDR leaf for those formats, with no content probing.
The host validates it and skips ordinary SDR inputs with an explicit reason.
This conservative menu visibility is not proof that a file is HDR. Known
SDR-expanded inputs retain that label in results and never acquire a claim of
genuine HDR through conversion.

**Images to SDR.** ImageIO SDR decoding, such as
`kCGImageSourceDecodeToSDR`, or a color-managed Core Image tone-mapping path
reconstructs HDR from the base and gain map or PQ/HLG signal. It maps highlight
roll-off, exposure, and gamut into the selected SDR space, sRGB or Display P3,
with the corresponding ICC profile. Display P3 is wide-gamut SDR, not an HDR
transfer function. A transfer-tag change or hard clipping is not tone mapping.
SDR output drops the gain map and obsolete HDR signalling. Section 3.5
governs other properties. The original remains recoverable
under either commit mode. Ordinary new-file operations that cannot preserve
HDR share this decoding and tone-mapping path and report `imageToneMappedToSDR`.
They never obtain SDR by discarding a gain map and keeping the default decoded
base. Replace requires an explicit Convert > SDR operation before such edits.

The current ordinary encoder preserves gain maps in JPEG/HEIC and full-depth
PQ/HLG pixels in direct PNG/TIFF conversions, verifying the encoded transfer
profile and depth. Quantized PNG, native-HDR geometry and other encoders use
the SDR/refusal policy rather than claiming unverified HDR preservation.
Automatic tone mapping preserves frame timing and streams animated frames;
encoded raster outputs are checked for remaining HDR. Allocation limits are
checked before tone-mapping and alpha-inspection buffers. These checks do not
replace the display and peak-memory acceptance gates.

**Video to SDR.** AVFoundation/VideoToolbox performs HDR-to-SDR tone mapping
into BT.709 primaries, transfer, and matrix. Before encoding, roll off the
top fifth of the RGB range to leave 2% headroom for highlights. Only MOV,
MP4, and M4V are candidate
containers for this path. Finder omits SDR for MKV, WebM, AVI, and FLV. The host
rejects those inputs with the existing unsupported-file error before opening
AVFoundation, including direct conversion requests (ADR 0022).
The Dolby Vision 8.4 route uses the
HLG-compatible base layer and reports that the output is SDR without Dolby
Vision dynamic metadata. Unsupported Dolby Vision profiles or missing required
base-layer information fail explicitly. Audio, timing, supported streams, and
playback properties retain the section 8.2 guarantees. Alpha-bearing sources need
a compatible output path or fail before writing.

**Quality gate.** HDR-to-SDR release acceptance uses real gain-map captures and
synthetic PQ/HLG ramps, grayscale, saturated colors, highlight detail, and video
temporal patterns. Decoded results must show a monotonic grayscale response,
neutral grays, preserved highlight distinctions without hard clipping, no
unexplained hue or exposure shift, and stable mapping across frames. Encoded
color tags and actual decoded luminance must agree. Results are compared with
the color-managed platform reference and viewed on HDR and SDR displays.
Record fixtures, measured tolerances, and device findings in `docs/spikes.md`.
Both new-file and Replace, metadata, cancellation, and Undo require acceptance.
A metadata-only check is insufficient.

### 8.13 Target conversion matrix

These are target pairs, not evidence of an implemented or tested codec path.
Each row defines all source-to-target pairs in that row. Availability requires
a native macOS framework or the approved permissive/in-house backend in
sections 3.7–3.8. Container extensions do not guarantee that every contained
codec works. The host validates actual codecs before writing. No Windows
component or unapproved dependency is introduced to fill a pair. The bundled
FFmpeg CLI only decodes inputs into a verified intermediate (section 25.3); it
never writes a user's output.

For still images, **I** is PNG, JPEG, HEIC, WebP, AVIF, JPEG XL, GIF, TIFF,
BMP, TGA, ICO, ICNS, SVG, and PDF. For video, **V** is MP4, MOV, M4V, MKV, WebM,
AVI, and FLV. For audio, **A** is MP3, M4A (AAC), M4A (ALAC), raw AAC, WAV,
AIFF, FLAC, OGG (Vorbis), Opus, CAF (PCM), and CAF (ALAC). “Except own format” uses the canonical
aliases in section 4.2. It suppresses only all-selection no-ops. An M4A source
still exposes both codec choices.

| Image inputs | Target pairs |
| --- | --- |
| PNG, JPEG/JPE, WebP, HEIC/HEIF/HIF, ICO, GIF still, SVG | Each input to every I target except its own format. PDF output always derives. These include Flect's PNG/JPG/WebP/HEIC/ICO/GIF/SVG pairs. |
| AVIF, JPEG XL, TIFF/TIF, BMP, TGA, ICNS | Each input to every I target except its own format; PDF output always derives. |
| PSD | PNG, JPEG, or TIFF using the ImageIO stored composite, always Derived. A visible warning explains that layers are not preserved in the export. The source retains its layers. Transparent composites use the configured background color for JPEG and report an additional transparency warning. |
| DNG, CR2, CR3, NEF, ARW, RAF, ORF, RW2 | Each decodable RAW input to every I target, always Derived. |
| Animated GIF, APNG, animated WebP, supported ImageIO sequences | GIF, APNG, animated WebP, retaining all frames/timing. Static targets refuse frame loss. HEICS writing is unsupported. |
| Multi-page TIFF | Multi-page PDF or TIFF with every page preserved; other destinations refuse page loss. |
| Any supported image | OCR to TXT; Make PDF from selected images. These exports always derive. Convert > ICNS/ICO are separate Transform actions. |

Animation conversions and edits retain finite loop counts, including absent
GIF loop extensions, or refuse an unrepresentable count before writing.
GIF stores a 16-bit repeat count after the initial play; ImageIO reports
total plays. WebP stores a 16-bit total play count; APNG uses 32 bits.
HEICS writing and multi-image formats without verified timing support refuse
conversion instead of selecting a primary frame. Make PDF
also refuses animation loss.
TGA uses ImageIO only. The host exposes its destination only when ImageIO
advertises both decoding and encoding; unsupported systems fail clearly.
Generated TGA round trips were verified on macOS 27; macOS 26 device
verification remains required. No universal macOS 26 codec claim is made.

SVG input blocks scripts and network loads. SVG output explicitly selects
traced paths (1–8 colors) or Base64-embedded PNG with dimensions and viewBox.
Embedded PNG is a raster wrapper. Opaque targets cannot silently flatten alpha.
A Derived conversion can use the chosen background color only with a visible
warning. Replace refuses actual alpha loss before writing; a fully opaque
alpha channel remains valid. GIF and traced SVG also check partial alpha,
which their binary transparency cannot preserve. The same new-file warning / replacement refusal
policy applies to HDR loss, using the section 8.12 tone-mapping path.
PDF exports retain their always-Derived mode.

| Video inputs | Target pairs and codec rules |
| --- | --- |
| MP4, MOV, M4V, MKV, WebM, AVI, FLV with supported video | Each input to every V target except its own container. Remux compatible streams first; otherwise use the validated output tuples below. |
| Every supported video input | GIF, animated WebP, APNG exports; PNG/JPEG thumbnail; every A format through Extract Audio if an audio track exists; SRT/VTT/TXT and translated SRT through Subtitles. |
| HEVC PQ/HLG and supported Dolby Vision 8.4 | SDR in a compatible MP4/MOV/M4V output under section 8.12. |

MP4/MOV/M4V encode H.264 or HEVC with AAC. FLV encodes H.264 with AAC.
MKV encodes H.264, HEVC, or VP9 with AAC or Opus. WebM encodes VP9 with Opus.
AVI encodes MJPEG with PCM. Compatible existing AV1 packets may be remuxed into
containers that support them; this does not provide AV1 encoding. Alpha
re-encoding uses HEVC-alpha/ProRes 4444 MOV or VP9-alpha WebM. Flect's M4A
video-conversion target is covered by MacEase's always-derived Extract Audio >
M4A. Audio-only M4A stays in Audio and never pretends to contain video.

| Audio inputs | Target pairs |
| --- | --- |
| MP3, WAV, AIFF/AIF, raw AAC, OGG/OGA Vorbis | Each input to every A target except its own format. AIF and AIFF share one target. |
| M4A AAC or ALAC, FLAC, Opus, CAF | Each input to every A target. Same-format leaves may be pruned where the codec is known by extension; M4A variants remain visible. Both CAF codec choices remain visible because its codec is unknown by extension. |
| AIFF-C/AIFC | Every A target through the existing AudioToolbox decoder when the contained codec is supported. Unsupported codecs fail before output. |
| Every supported audio input | SRT, VTT, TXT, translated SRT via the shared subtitle pipeline, always Derived. |

Lossy rates and MP3 CBR/VBR come from Settings. Lossless output retains source
precision and speaker layout where supported, rather than forcing 16-bit PCM.
Unsupported layouts and extra streams follow the protections
in sections 3.5 and 8.3. WMA and the other fallback-decoded formats of
section 8.3 are inputs only, never targets, and always produce new files.

| Text source | Structural or decoded-text targets |
| --- | --- |
| CSV | TXT, JSON, XML, HTML, Markdown. Structural targets require a header and at least one row. |
| JSON | TXT, CSV, XML, binary property list, XML property list, YAML, TOML. CSV requires an array of flat objects. Property lists, YAML, and TOML use the strict typed mappings in section 8.7. |
| XML | TXT, JSON, with the documented attribute/text mapping. |
| INI, CFG, CONF | TXT, JSON, XML. CFG/CONF share INI key-value semantics. |
| HTML, HTM | TXT preserving source text; TXT (Rendered) and PDF through restricted WebKit. |
| SRT / VTT | TXT preserving source text; WebVTT / SRT within the plain-text subtitle subset. |
| Markdown, MD | TXT preserving source text; HTML and PDF through cmark-gfm safe mode and restricted WebKit. |
| YAML, YML, TOML | TXT preserving source text; JSON with the typed mappings in section 8.7. |
| TXT, TEXT | Encoding and line-ending conversions; no redundant TXT target. |
| Every other text extension in section 4.3 | TXT, preserving decoded content. This includes TSV and source code. |
| Every classified text source | UTF-8, UTF-8 BOM, UTF-16 LE BOM, Shift_JIS encoding; LF or CRLF endings. |
| JSON only | Pretty Print, Minify, Sort Keys in the same extension. |

Structural and TXT conversions always derive. CSV output uses UTF-8 BOM;
other structural outputs use UTF-8 without BOM. Encoding and JSON edits honor
the output mode. Format conversion does not claim lossless XML round trips.
Any unsupported mapping fails with an offending path rather than dropping values.

| Other sources | Target pairs |
| --- | --- |
| PPTX | PDF, PNG, JPEG, SVG, Markdown, HTML and TXT through SwiftOffice. Always Derived. |
| XLSX | PDF or one CSV or TSV per sheet through SwiftOffice. Always Derived. |
| DOCX | PNG, JPEG, SVG, Markdown and HTML through SwiftOffice. PDF and TXT through bounded AppKit import. Always Derived. |
| ODT, RTF, RTFD | PDF and TXT through bounded AppKit import. Always Derived. |
| Binary/XML plist | JSON with typed dates and base64 payloads; always Derived. |
| PDF | PNG or JPEG pages, TXT; selected pages to PDF; one PDF per page; two or more PDFs to merged PDF. Exports always derive. PDF-to-PDF transforms include compression, rotation, password changes, watermark and page numbering (section 8.6). |
| Selected images | One PDF through Make PDF. This export always derives. |
| Selected folders | ZIP, 7z, TAR, tar.gz, one archive per root; explicit aggregate creation retains section 8.4 behavior. |
| ZIP, 7z, TAR, GZ/TGZ/tar.gz, BZ2, XZ, RAR | Extracted tree, subject to password, path/link, quarantine, and expansion limits. No archive-to-archive menu or RAR creation. |
| Analyze | CSV, JSON, HTML, TXT, Markdown, from one combined multi-root report. |
| Folder Tree | Clipboard, TXT, Markdown; optional folders-only. |

**Evaluated and deferred.** WMA encoding remains deferred pending a maintainable
permissive ASF/WMA encoder (WMA decoding and audio extraction use the staged
fallback in section 25.3). AV1 video encoding needs timed-video rate control,
container integration, quality, performance, cancellation, and target-size proof;
libaom AVIF still support does not establish those capabilities. AVI MPEG-4
Part 2/MP3 encoding parity remains deferred; native MJPEG/PCM is the v1 target.
Alternative local transcription backends need demonstrated language/accuracy
benefit, licensed models, offline asset management, memory, and cancellation
acceptance. Apple Speech remains the v1 backend. None of these deferred choices
appears as a supported menu target.

**Safety boundaries retained.** Do not copy Flect behavior that silently drops
frames, streams, playback properties, alpha, or channels, treats an oversize result as
successful target compression, removes byte-equality proof, deletes every
copy of a duplicate group, overwrites reports, or abandons durable Undo.
New-file mode does not relax these boundaries. Explicit exports disclose their
scope and omissions. Favorites, menu reordering, recursive folder media actions,
and cloud workflows are not parity requirements.

### 8.14 ZIP browsing

Browse Contents opens a resizable window at normal level. Each window owns its
tasks and temporary content. It supports every UI language, keyboard
navigation and system appearance settings.

**Browse Contents.** The menu requires one ZIP. A seekable libarchive reader
lists central-directory metadata without expanding all members. A cancellable
preflight counts actual central records before libarchive allocates its index.
Listing is limited to 100,000 entries, 32 MiB of names, extra fields and comments,
and 256 path components. End-of-central-directory search covers the largest
65,535-byte comment; a valid comment of that size is read through a logical
view ending after the end record. Entry names are decoded as in section 8.5
and displayed through the inert-text rule of the Finder Preview archive list
(section 25.1). The hierarchy also limits retained paths to 32 MiB.
Empty ZIPs are valid. Hierarchical rows distinguish duplicate paths by stable entry identifiers.
AppleDouble members remain visible and are not implicitly expanded.
Search uses names and paths without opening member contents.

Only selected regular files are materialized for preview, at most 256 MiB per
file, within managed private local staging even when the archive is read-only.
Images, PDFs, audio and video use native viewers; text is read-only. HTML and
scripts are displayed as text, never executed. Text previews may show a clearly
labelled bounded prefix. Unsupported formats show file information and Save.
Passwords remain in window memory only. There is no external-application launch.

Absolute or parent-traversing paths, links and special files are refused.
Declared sizes, actual expanded bytes and CRCs are checked before preview or
export. Selective export uses the existing expansion limit. Source identity,
size and modification checks prevent reusing an index for a changed archive.
Resource-limit failures are explicit; entries are not silently omitted.

A single-file save selects its name with the same save panel as Report Save,
which refuses a taken name. Multiple files or a
folder select a destination directory and create `archive-stem_selected`,
retaining the selected hierarchy. Overlapping selections are deduplicated;
duplicate directory records share one exported directory; conflicting file paths
never overwrite each other. A selective export scans the archive once for all
selected files. Empty members and folders
remain valid outputs after successful archive decoding. Exports preserve
quarantine and use the existing collision-safe, verified, undoable Derived
commit path. Saved files outlive their browsing window.

Closing stops readers and renderers, waits for writers, and removes owned
temporary files. Closed sessions cannot create more content. Failed removals
remain registered for retry, including at the next host launch after a crash.
Normal application quit also closes these sessions before termination.

## 9. Presets

Platform presets ship as `Packages/MacEaseKit/Sources/Engine/Resources/platform-presets.json`.
User edits are stored in `~/Library/Application Support/MacEase/platform-presets.json`
and win over the bundled file per preset ID. Settings > Finder Menu can reset each
preset.

Compress menu items show an edited name with or without a size limit. Unedited
names keep the menu's own wording, such as Instagram Reels for video.

Schema: `{ "id", "name": {"en", "ja", "zh-Hans", "ko"}, "image": {...}?, "gif": {...}?, "video": {...}?, "audio": {...}? }`
with optional fields `maxBytes`, `maxWidth`, `maxHeight`, `maxFrames`,
`maxDurationSeconds`, `aspect` (`{"min": "4:5", "max": "1.91:1", "fit": "crop"}`,
fit `crop` or `letterbox`), `formats` (accepted formats; the source format is
kept when listed, otherwise the first is used), `videoCodec`, `audioCodec` and
`quality` (0 to 100).

Video compression honors the edited container and codecs. The source container
is kept when listed in `formats`; otherwise the first listed format is used.
Supported combinations are MP4, MOV or M4V with H.264 or HEVC and AAC; WebM
with VP9 and Opus; and MKV with H.264, HEVC or VP9 and AAC or Opus. Unsupported
combinations are rejected on save and before execution. Omitted formats default
to MP4; omitted codecs default to H.264 and AAC. WebM requires explicit VP9
and Opus selections (ADR 0010).

General menu slots are editable and resettable alongside platform presets.
Percentage, pixel, byte-target, and angle edits preserve stable IDs, validate
inline, and publish resolved values and labels in a new catalog version.
Engine slot values accept integer percentages from 1 to 1,000, pixel edges
from 1 to 16,384, and compression targets from 1 to 10,000 decimal MB.
The extra angle accepts finite degrees from -360 to 360 and defaults to 45.
Resetting a slot removes its override and restores its bundled value.
Existing stored byte limits retain their units. MacEase uses decimal MB
(1,000,000 bytes), not Flect's MiB values behind MB labels. Invalid values or
codec/container tuples fail on save and again during planning.

Animation defaults are width 480 px, 15 fps, 256 colors where applicable,
ordered dithering, infinite loop, and full duration. Settings can change these
without an extra per-run animation panel. The GIF for X preset retains its
size, dimensions, and frame-count limits. Frame rate and loudness expose saved
editable values without generic Custom panels.

Bundled defaults below remain editable product values, not a guarantee of an
external service's current upload limits:

| ID | Image | GIF | Video |
| --- | --- | --- | --- |
| `discord` | 20,000,000 B | 20,000,000 B | 20,000,000 B, MP4 H.264 + AAC |
| `x` | 5,000,000 B, JPEG/PNG/WebP | 15,000,000 B, ≤ 1280×1080, ≤ 350 frames | 512,000,000 B, ≤ 1920×1080, MP4 H.264 + AAC |
| `instagram` | 8,000,000 B, JPEG, width ≤ 1440, aspect 4:5 to 1.91:1 (crop) | — | Reels: 9:16 1080×1920 (crop default, letterbox option), MP4 H.264 + AAC |
| `line` | — | — | ≤ 300 s (one over-limit input opens Trim one second under the limit, then compresses; a multi-input request skips over-limit items with a reason, ADR 0010 as amended here), ≤ 1920×1080, MP4 H.264 + AAC |
| `email` | 18,000,000 B (25 MB attachment limit minus Base64 overhead) | 18,000,000 B | 18,000,000 B, MP4 H.264 + AAC |
| `web` | WebP, long edge ≤ 1920, quality 80 | — | — |

## 10. Apple Intelligence

Shown only when `SystemLanguageModel.default.availability == .available` and
AI features are on in settings. The host refreshes the menu file when
availability changes.

**AI rename** (`image.aiRename`, `pdf.aiRename`, `folder.aiRename` for a folder's direct image and PDF children):

- macOS 27 and later: the image (or the first PDF page rendered at 1024 px) is
  passed to the on-device model as an image attachment, together with the
  existing name and creation date.
- macOS 26: the input is text only: Vision OCR text, Vision
  `ClassifyImageRequest` labels with confidence ≥ 0.3, EXIF date and camera, and
  the existing name, truncated to about 2,000 tokens.
- The model returns a short descriptive name in the UI language (letters,
  digits, spaces, hyphens; at most 60 characters). Names are shown in the AI
  rename panel and applied only on confirmation. Collisions get numeric suffixes.

## 11. Onboarding and first launch

One **Welcome** window replaces the multi-page wizard. It shows the app icon,
**Set Up MacEase**, and one sentence describing the Finder workflow.
No Flect tagline, illustration, or asset is reused.

The checklist holds only what can be finished in the window: the Finder
extension with Turn On, Notifications with Allow, and Open at login with its
default-on switch, applied on Done. Turn On runs
`/usr/bin/pluginkit -e use -i <host ID>.FinderSync` and then reads
`FIFinderSyncController.isExtensionEnabled`; the row shows On only when that
read says so, because pluginkit exits 0 even for an unknown ID. If pluginkit
fails or the state stays off, the window says why in one sentence and opens the
extension's System Settings pane. Turn On is the default button until the
extension is on, then Done. Notifications show Allow until macOS has asked,
then On or Off; a denial is changed in Settings > General. Folder access and
Full Disk Access are in Settings, and completing Welcome asks for no
permission the user did not click (ADR 0091). Status
refreshes when the app activates. Done permits incomplete rows.

If translocated or outside `/Applications` and `~/Applications`, the checklist
is replaced by Move MacEase to Applications guidance and Quit MacEase. Done is
disabled until relocation. The regular window has no pages, dots, or step
animation. It supports keyboard navigation, native state labels, larger text, and
Reduce Motion.

After Done, if Finder Sync remains disabled, the menu bar shows Turn On Finder
Extension, which switches it on in place like Welcome and opens the System
Settings pane only when that fails, until it is enabled, and the status item shows its attention badge
until the menu is opened. Settings > General > Show Welcome Window…
reopens this window.

A normal launch without an operation, reopening the running app from Finder,
Spotlight or Dock, and `macease://open` all show Welcome if onboarding is
incomplete, otherwise Settings. `applicationShouldHandleReopen` uses the same
routing. A Finder run request routes directly to its operation and essential
panel or Activity, without opening Settings as a side effect. The extension's
Open MacEase fallback follows the same open route.

## 12. Updates

When **Check for updates automatically** in Settings > General is on (the
default), the host requests
`https://api.github.com/repos/TKY-27/MacEase/releases/latest` at launch and at
most once every 24 hours. With it off, no automatic request is made (ADR 0081).
**Check for Updates** in the menu bar always requests, ignoring both the switch
and the interval. A version found earlier stays available until a later check
clears it. When the tag is
newer than the running version (semantic versioning), it shows a notification,
a first menu bar item and a first item inside the Finder MacEase submenu.
All three open the same single Update window through the existing window
presenter. The compact native window is approximately 460 points wide, with no
decorative cards. It shows the available and running versions, **Download from
Official Site**, **Later** to close, and **How to update** with these steps:

1. Quit MacEase from the menu bar.
2. Move the old MacEase in Applications to the Trash.
3. Open the downloaded file and drag MacEase into Applications.
4. Open MacEase.
5. Turn on MacEase again in System Settings > General > Login Items & Extensions
   > Finder, and allow folder and privacy access again when macOS asks.

**Open Extension Settings** uses Finder Sync's extension management interface.
The download button opens the official website. Japanese UI opens
`https://macease-site.pages.dev/ja/#download`; other UI languages open
`https://macease-site.pages.dev/#download`. Stored release-page URLs are migrated
to this destination. Clearing update availability closes the Update window. No app
update is downloaded or installed automatically. A confirmed available version
is notified again after 24 hours while notifications are enabled, including
after app relaunch; a newer version notifies immediately. Manual checks do not
repeat a notification within that interval. Network errors are logged and
ignored until the next check.

## 13. Error handling

- Input validation accepts only regular files and directories after resolving
  symlinks. Special filesystem entries are rejected before content reads,
  including panel previews.
- Errors are typed per domain (decode, encode, commit, unsupported codec,
  permission, cancelled, target unreachable, invalid input). Each maps to a
  localized, single-line failure headline naming the action and file, explaining
  the cause and suggesting a next step. Cancellation remains neutral. Decode,
  encode, commit, unexpected-error, unsupported-codec and malformed-input strings are
  available through Activity's Details disclosure, separate from the headline
  and notifications. Empty diagnostics do not show an empty disclosure.
- Successful operations with ItemWarnings remain successes. Concise notes explain
  format limits or other output differences without suggesting failure. Omit
  routine original-retention boilerplate; retain meaningful exceptions such as
  a requested replacement becoming a new file because Trash is unavailable.
- Non-finite audio samples fail decoding with a typed error. Floating-point
  input values must be finite and representable before integer conversion;
  invalid operation parameters fail validation.
- Expected per-item errors end the item as failed; the batch continues. There
  are no silent fallbacks: a fallback path (for example dav1d instead of
  VideoToolbox) is a defined behavior, not error recovery.
- Video audio conversion and extraction reject timelines requiring more than
  ten minutes of synthesized silence in total per operation. The remaining
  budget is checked before filling each gap so sparse malformed timelines
  cannot trigger unbounded output work.
- When encoding AAC for MP4, MOV or M4V, pass PCM to the final asset writer
  so the file signals the encoder delay and end padding (ADR 0115).
- Native audio packet copies into MP4, MOV, M4V, and native audio extraction
  preserve source priming, end padding, and edited presentation times through
  edit lists and trim attachments. Matroska and WebM retain Opus CodecDelay and
  SeekPreRoll. Other native audio copied into Matroska or WebM keeps its
  priming packets: the leading trim becomes CodecDelay and trailing trim becomes
  DiscardPadding. Later leading trims keep whole packets as below. AAC tracks
  store the AudioSpecificConfig core rate as SamplingFrequency and a
  differing SBR rate as OutputSamplingFrequency. Copied audio in AVI and FLV, and
  Matroska CodecDelay audio copied into AVI, FLV or extracted audio, uses whole
  packets on the edited presentation timeline, starting at or after the trim
  origin without negative timestamps or trailing padding. Its start may differ
  by up to one audio frame. For full Matroska copies into MP4, MOV or M4V,
  keep every packet and signal one contiguous 1,024-frame AAC-LC priming
  packet using the native timing bridge (ADR 0116). Other Matroska CodecDelay
  layouts retain the previous native copy behavior and may play the priming.
  Rate-changing audio edits fail with an unsupported-timing
  error before their packets are appended (ADRs 0023, 0024 and 0056).
- AVI indexes reject duplicate or overlapping OpenDML chunk references.
  Index reads are capped at the smaller of the file size and 128 MiB;
  records are capped at the smaller of the file size divided by the index
  entry width and 4,000,000. OpenDML references are capped at 65,536.
  These limits are checked before index allocation or record accumulation,
  and index traversal checks cancellation (ADR 0010).
- Image memory checks separate individual frames from retained frame sets.
  The 1.5 GB resident target reserves 500 MB for frameworks and leaves 1 GB
  for explicit working buffers. A single decoded frame can use that 1 GB,
  including aligned rows and frame overhead. Animated image edits decode,
  transform and encode one frame at a time. Border trimming uses a separate
  bounds-union pass; compression retries decode again and retain only timing
  summaries. GIF output uses per-frame palettes through the streaming writer;
  APNG and WebP use incremental writers. TIFF pages and image-to-PDF inputs
  retain the 250 MB cumulative cap. Transform and encoder checks
  account for additional pixel copies before allocation. Limits are estimates
  of explicit allocations, not a substitute for the full-app memory acceptance
  check in section 16. Full-resolution 200 MP transforms and encoders remain
  limited by their additional buffers; accepting a 200 MP source does not
  imply that every operation fits. Broader support requires tiled processing.
  PNG conversion omits optional lossless optimization when only that step
  exceeds the workspace limit, and reports a warning. Pixels and resolution
  are preserved. PNG target-size compression also reports that warning and
  continues with its palette candidates when lossless optimization exceeds
  the budget.
- PDF-to-images and PDF OCR release each rendered page before the next.
  Each rendered page has a one-third share of the 1 GB working budget for
  its canvas, snapshot and writer or recognition buffer. Completed pages
  do not consume later pages' pixel budgets.
- ICO directory ranges must be disjoint. The icon fallback decodes only the
  largest representation. ICNS chunks are traversed sequentially. Icons keep
  their 100 MB cumulative decode and traversal cap. Eager encoded input reads
  have a separate 250 MB cap before copying. ImageIO and PDFKit do not expose
  payload offsets, so retained-image budgets and cancellation bound their
  traversal without adding format parsers (ADR 0010).
- Video re-encodes bake right-angle display rotations and mirroring into
  pixels. Stream copies retain the complete display matrix when the output
  supports it. Sheared, scaled and non-right-angle source display matrices
  fail before replacement. User-requested arbitrary-angle rotation remains
  supported (ADR 0010).
- Permission errors from TCC tell the user which location needs access and link
  to the relevant System Settings pane.
- Unexpected errors are logged with `Logger` (subsystem `io.github.tky27.MacEase`)
  including the operation and file extension, never file contents.
- The extension never shows alerts. If the host cannot be launched, the menu
  shows only "Open MacEase".

## 14. Security and privacy

- URL token verification (section 3.3).
- Untrusted files are decoded in the host process. Native libraries stay at
  current versions; security updates to them trigger a patch release.
- Archive extraction uses libarchive's secure flags and never follows symlinks
  outside the destination.
- SVG rendering blocks all network loads and scripts.
- Media is opened with external references forbidden (section 8.2).
- Finder Preview treats files carrying `com.apple.quarantine` as restricted and
  renders HTML statically and offline unless the user grants a file version
  network access or trusts its folder (section 25.1).
- Automatic update checks can be turned off (section 12).
- No analytics, no crash reporting service. Logs stay local.
- **Diagnostics & Logs** is a separate window available from the menu bar,
  Window menu and Advanced settings. Refresh reads local app, Finder, tool,
  organization and history status. Distinguish unchecked folders from
  inaccessible ones. Report pending recovery or a failed history write
  even when read-only jobs can run. Show at most 300 redacted entries from
  this process in the last hour. Copy Diagnostics excludes logs.
- **Report Issue…** starts a local draft. Allow only area, operation ID and
  failure category, plus optional versions, architecture and health flags.
  Exclude user text, error payloads, paths, URLs and logs. Preview the report
  and URL before opening the GitHub form. MacEase makes no network requests
  for either feature. Only an explicit browser action passes fields to GitHub.
  The user submits the issue there.
- The menu file and history are mode 0600.

## 15. Localization

- String Catalogs for English (development language), Japanese, Simplified
  Chinese (`zh-Hans`) and Korean (`ko`) in the app and the extension.
- System uses the first supported language in the macOS preferences, otherwise
  English. Traditional Chinese alone therefore shows English.
- Presets saved before ADR 0129 lack `zh-Hans` and `ko` names. They show the
  bundled name while the English name is unedited, otherwise the edited English.
- The host writes localized menu titles into the menu file in its own UI
  language, so the Finder menu always matches the app's language setting.
- Formats and units use the current locale; file sizes use `ByteCountFormatter`
  with decimal units.
- Every catalog key has a Japanese, Simplified Chinese and Korean value with
  the same placeholders, and every `NS…UsageDescription` of the app and its
  extensions has all four languages. App-hosted tests enforce both and check
  that the app and extension ship every selectable language. Japanese uses one term per
  concept, no space between Latin and Japanese text, full-width parentheses
  and `：` before a reason, and 取り消す for Undo (元に戻す remains Revert).

## 16. Non-functional requirements

Reuse directory metadata and the last filtered sort order in RenameInventory.
Read single EBML bytes directly from the file window. MediaDownloader may reuse
a verified probe only when its path, stamp and current identity match.

| Requirement | Target | Verification |
| --- | --- | --- |
| Menu build time | `menu(for:)` ≤ 30 ms for 1,000 selected items | Unit benchmark of the menu model plus manual check |
| Request transport | 5,000 paths in one request | Automated host test of URL parsing; manual end-to-end check |
| Image conversion | 12 MP HEIC to JPEG ≤ 0.5 s on M1 | `scripts/bench.sh`, manual |
| Video compression | 60 s 1080p30 H.264 15 Mbps with AAC to 20 MB ≤ 30 s on M1 | `scripts/bench.sh`, manual |
| Memory | Peak resident memory ≤ 1.5 GB for any single item except 8K video (and ~1.56 GB accepted for large PNG target-size compression in section 21.1 / ADR 0048) | Actual Release app: Instruments or Darwin kernel resident high-water mark |
| Large batches | 1,000 images processed without UI stalls; menu bar stays responsive | Manual |
| Idle | Host idle CPU ≈ 0%, resident memory ≤ 80 MB | Manual |

For v1.0.0, the owner approved the available Apple M5 Mac running macOS 27
as the physical acceptance machine. M1 performance and macOS 26 physical-Mac
results are not claimed. The numerical targets remain unchanged; macOS 26
checks use the available VM where applicable (ADR 0030).

When Instruments cannot record, `/usr/bin/time -l` may measure the actual
Release host from launch through verified commit and process exit. Its
`maximum resident set size` is the kernel high-water mark, in bytes. Report
peak physical footprint separately; sampled RSS alone can miss peaks.
Neither a standalone converter nor finite fixtures prove an arbitrary-input
memory bound (ADR 0031).

`scripts/bench.sh <operation> <file> [preset]` runs one operation on a copy of
the file in a scratch volume; run it under `/usr/bin/time -l` to read peak
memory. Measured on 2026-10-21 (Apple M5, macOS 27.0.1, details in
`docs/spikes.md`): media, PDF, archive, checksum and folder-compress items
peak at or below 520 MB; the idle host uses 15 MB after launch and 44 MB after
twelve heavy batches at about 0.1% CPU. Those measurements put text encoding,
line-ending and JSON formatting of 200–400 MB files at 1.2–2.5 GB.

The 2026-10-22 Release follow-up measures generated-file conversion, staged
writing and output verification in a standalone executable. A 400 MB UTF-8
fixture peaks at about 8 MB RSS for UTF-16 or CRLF output. This excludes the
host, JobEngine and final commit, so it does not establish full-app acceptance.
The JSON result from that run predates the streaming scanner: its 200 MB
record fixture peaked at 917 MB RSS while retaining the input and value tree.

The 2026-10-23 implementation streams Pretty Print and Minify and uses
file-backed indexes for Sort Keys. The bounded natural comparator also keeps
complete keys and collation state on disk (ADR 0032). Actual Release-app kernel
measurements cover a 200 MB dense array, 200 MB secondary-weight, combining-mark
and non-ASCII numeric keys, and 3.2 GB random keys. Peak RSS is 129–140 MB;
peak physical footprint is 73–77 MB. Every output passes an independent byte
check and every source remains unchanged. The comparator has a fixed page
budget independent of key length; finite measurements alone do not establish
that bound. Earlier whole-key results remain historical evidence in
`docs/spikes.md`, alongside measurement limits and release acceptance records.

## 17. Testing

- `swift test` in `Packages/MacEaseKit` covers classification, menu model,
  token and URL parsing, presets, planners, commit sequences (on a temporary
  volume folder), history and undo, text conversions, every in-house format
  with its acceptance metric, and property-based / differential invariants
  (`FormatInvariantPropertyTests`, `HotPathInvariantPropertyTests`, plus
  `PreviewTokenizerTests` in `MacEaseAppTests`) across SIMD/vDSP codecs, POSIX
  path validation and shell quoting, UTF-8 streaming text, and concurrency gates.
- Fixtures are generated at test time where possible (synthetic images, tones,
  music-like signals, gradient video through AVAssetWriter). Small committed
  fixtures (under 1 MB total) cover formats that cannot be generated, such as a
  RAR archive or an AVI from a third-party encoder.
- Tests that need hardware or OS capabilities missing on CI VMs (Apple
  Intelligence, hardware encoders, HEIC encoding, Speech assets, Translation
  models) check the capability first and call `XCTSkip` (or Swift Testing
  `.enabled(if:)`) when it is missing. `make test-device` runs the full suite
  locally on a real Mac. Both the package and app reports must contain tests and have zero skips.
- For daily development, `make test-quick` separates the two real-time
  download watchdog tests. Run them alone with `make test-download-timing`.
  They remain in `make test`, CI and `make test-device`. Device acceptance
  prepares the Xcode project and bundled helpers once for both builds.
  Notification and legacy preference checks run in the app suite and can
  be selected with `make test-feedback` (ADR 0123).
- App-hosted tests run in English (`test.language: en`, region US in
  `project.yml`), so message tests assert literal English; Japanese strings are
  asserted through the `ja.lproj` catalog.
- Target-direction acceptance covers schema-4 grouping after pruning, per-leaf
  visibility and migration, stale catalogs after value edits, mixed-kind counts,
  single-input limits, every scheduled conversion pair, and explicit deferred
  capabilities. Menu presence alone does not prove a conversion works.
- Real-Mac acceptance exercises Finder invocation, retained panels, Activity's
  automatic display for failures and questions, focus behavior (section 6),
  notification deduplication, Settings,
  Welcome/reopen/open routing, larger text, light/dark appearance,
  Reduce Motion, Reduce Transparency, and Increase Contrast.
- Both output modes require device checks of actual final names and formats,
  original retention or Trash identity, collision races, cancellation, partial
  batch failure, history persistence, and stamp-checked Undo. Folder exports,
  loose PDF pages, and reports must never overwrite occupied destinations.
  HDR acceptance follows section 8.12, including display checks.
- Performance measurements live in `scripts/bench.sh` and are not part of CI.
- Before each release, the operator runs the manual checklist in
  `docs/spikes.md` on macOS 26 and macOS 27 (menu levels, transport, menu file
  entitlement, translocation detection, update survival of permissions).
  For v1.0.0, macOS 26 VM results supplement the approved macOS 27 physical
  acceptance machine; unavailable physical hardware alone does not block
  publication. Failed checks remain release blockers (ADR 0030).
- For v1.1.0 through v1.4.0, the owner excludes actual VoiceOver operation and the final
  macOS 26 VM visual smoke test from mandatory acceptance because they are
  unavailable in the owner's environment. Both remain unverified, not passed.
  Existing physical-machine checks and earlier VM results remain evidence;
  all other required checks remain publication gates (ADRs 0036, 0038 and 0042).
  From v2.1 onward, actual VoiceOver support and verification are excluded
  across future releases while native labels are preserved (section 21.3, ADRs
  0047 and 0048).

## 18. Build, CI, signing and release

Build the Go bridge without debug symbols and use full link-time optimization
for HatchZip. The install scripts request lossless file system compression on
the signed app and verify it before replacement. Keep all bundled tools and models.

- `make bootstrap` installs XcodeGen, CMake, Meson, Ninja, pkg-config, Rust/Cargo,
  Go and Python 3.11 with Homebrew when missing, builds `media-tools`, the v3
  `toolkit` (`macease-age`, `ai-audio`, `upscaler`) and `CNative.xcframework` /
  `macease-hatchzip` (`scripts/build-deps.sh`), and generates the Xcode project.
  `make install-dev` installs and opens `MacEase Dev.app` in `/Applications`
  signed with a persistent local development identity so TCC grants survive
  rebuilds.
- **CI (`.github/workflows/ci.yml` → `.github/workflows/ci-toolchain.yml`)** on
  pushes and pull requests to `main`:
  - `lint` on `macos-26`: `make lint` (`swift format lint --strict --recursive`
    plus comment checks and the Finder boundary probe in `scripts/check-finder.sh`).
  - `verify` matrix across `xcode-26` (`macos-26`, newest stable Xcode 26) and
    `xcode-27` (`xcode-27` image, generally available since 2026-10-15, newest
    stable Xcode 27), resolving symlinked bundles to exclude beta/RC aliases
    and asserting the same Xcode build number across every job:
    - `preflight` + `deps`: look up exact-hashed reuse caches for the three
      independent dependency components (`media-tools`, `toolkit` with the
      pinned GitHub API asset fetched via the read-only workflow token, and
      `native-deps`); build only missing components in parallel, save reuse
      caches immediately on build success, and upload `tar` artifacts for
      mandatory inter-job handoff (including read-only fork PRs).
    - `package-build` + 5-shard `package-test`: regenerate notices
      (`scripts/generate-notices.sh`), run `make test-build test-age
      test-js-isolation`, build `MacEaseKit` tests once with locked resolution
      (reusing an incremental SwiftPM cache), transfer the trimmed test bundle
      and shard plan via `tar` artifact, and run all 5 shards in parallel with
      `swift test --skip-build --no-parallel` and exact test-count verification
      (ADR 0060).
    - `app-build` and `app-test`: run `make build` (Debug build and Mach-O
      signature verification) and `make test-app` (`DebugTests` host) on
      separate clean runners in parallel with the package pipeline.
- **Signing.** Releases are signed with a self-signed code-signing certificate
  ("MacEase Release"), not notarized. A stable certificate keeps macOS privacy
  grants (TCC) and the Finder extension's enabled state across updates, which
  ad-hoc signatures do not. `scripts/create-signing-identity.sh` creates the
  certificate and writes the values for the repository secrets
  `MACEASE_CERT_P12_BASE64` and `MACEASE_CERT_PASSWORD` to files, never to the
  terminal; `--set-secrets` sets them with `gh`. Debug builds are
  ad-hoc signed.
- **Hardened Runtime.** Enable it for the host, extension and every bundled
  Mach-O in Debug and Release (ADR 0069). Only the host receives the Apple
  Events entitlement for Finder Automation. In normal Debug and Release builds,
  only Python, FFmpeg, ffprobe and
  the two sherpa audio executables disable library validation, because the
  configured identities have no Apple Team ID. No bundled process allows JIT memory.
  The host and extension retain library validation. No unsigned-executable-memory
  or DYLD-environment exception is granted. Nested code is signed before its
  enclosing bundles; packaging verifies runtime flags and strict signatures.
  The host remains unsandboxed; the Finder extension remains sandboxed.
  App-hosted tests use an isolated `DebugTests` configuration with its own bundle
  ID and support folder. Before app tests, Make checks only the idle
  test host’s Metal archive usage cache and resets it at 512 KiB to leave
  room for the suite ([measurements](spikes.md#metal-archive-usage-in-the-app-test-host-2026-12-31)).
  Keep the default WebKit and temporary directory environment.
  Only that test host disables library validation to
  load unteamed XCTest/package bundles; normal Debug and Release do not.
  The test host (`MacEaseInteractive` is `NO` only in `DebugTests`; a missing
  key or any other value means an interactive app) never
  becomes a regular app, never activates itself, creates no menu bar status
  item and orders its windows behind
  the desktop picture, so a test run leaves the Dock, the menu bar and the
  frontmost app alone; editors still decide the activation policy and tests
  check that decision (ADR 0106).
  Exception measurements use ad-hoc signatures. Equal behavior with the
  self-signed release identity is inferred from its absent Apple Team ID;
  that identity was not used in the recorded validation.
- **Release (`.github/workflows/release.yml`)** runs on manual dispatch from
  `main` on the `xcode-27` image. Build the pinned dependencies and notices,
  archive Release for arm64 and sign the nested code, extension, app and DMG
  with the existing MacEase Release identity. Before signing the audio tools,
  verify every runtime file against its manifest. Refresh only the signed code
  hashes and verify the complete manifest again. A missing key or mismatch fails
  the build. Verify the DMG, corresponding media source archive, both SHA-256
  files, stamped installer and detached signature. Exercise installation from
  that DMG. Stage the six assets in a draft targeting the workflow commit, with
  notes from the matching `CHANGELOG.md` section. Complete section 17 on the
  signed candidate before publishing the same bytes under `v<version>`.
- For v1.1.0 through v1.4.0, GitHub Actions remains disabled by owner instruction. Build the
  signed DMG locally from the tag commit and publish it with its SHA-256 and
  release notes. Verify anonymous downloads and `releases/latest`; do not
  report the local checks as successful GitHub Actions runs (ADRs 0036 and 0037).
- **Install window.** `make dmg` builds a writable HFS+ image, attaches it
  with `-nobrowse`, writes the window layout with
  `swift scripts/make-dmg-window.swift layout <volume>`, detaches it and
  converts it to ULMO. The layout is a `.DS_Store` written directly, with no
  Finder scripting, so packaging needs no Automation consent (ADR 0078). The
  window is a 600 × 360-point icon view without toolbar, sidebar or status bar,
  with 128-point icons and 13-point labels, MacEase.app centred at (160, 164)
  and Applications at (440, 164), over `scripts/dmg-background.tiff`: a pale
  ground with the app icon's highlighted menu row (a blue capsule with a white
  bar and chevron) between the icons and no text.
  `swift scripts/make-dmg-window.swift background` regenerates the image. The
  exact window height, label placement and label colour in Dark Mode have not
  been checked in Finder.
- A disk image installed by hand retains quarantine. For the first launch,
  README documents **Open Anyway** for the app in Privacy & Security.
  After signing the final DMG, packaging stamps the version and its SHA-256 into
  `dist/install.sh` and signs the script with a detached signature. Both assets
  ship with the DMG. The unstamped template refuses to run. The documented
  Terminal command checks the detached signature against the pinned release
  certificate before executing any downloaded script.
- The verified installer fetches that version's DMG over HTTPS into a private
  directory. It verifies the embedded digest and pinned signer before mounting
  read-only, then checks the staged app's deep signature, signer, identifier
  and version, and installs it without a quarantine attribute, so this path
  needs no Open Anyway.
  The default destination is `/Applications`. An existing bundle must pass
  signature, signer and identifier checks before replacement, and is kept
  when it is newer than the installer. An explicit
  destination stages the installation without launching. A local DMG can be
  supplied for offline verification (ADR 0090).
- Finder Sync must be on for the direct menu. Welcome turns it on in place
  (ADR 0091). The Release host also offers applicable file operations in
  Finder Services with the extension off. Neither path requires Full Disk
  Access for setup.
- Homebrew is not used. A cask failing Gatekeeper is not accepted in the
  official tap since September 2026, and a personal tap adds nothing over the
  DMG while the first launch still needs Open Anyway.

## 19. Out of scope for v1

*(Baseline v1 exclusions; items later superseded are cross-referenced inline.)*

- Intel Macs and macOS earlier than 26.
- Mac App Store, notarization, automatic update installation.
- Evaluated but deferred: AV1 video encoding, WMA encoding, AVI MPEG-4
  Part 2/MP3 encoding, and alternative transcription backends (section 8.13).
- WMV decoding *(added in section 25.3 via staged fallback)*, RAR creation, DRM-protected media.
- SDR-to-HDR conversion of any kind (owner decision, 2026-10-21).
- Recursive media processing of folder contents (media operations act on
  selected files only).
- Cloud upload, sharing *(temporary private-LAN QR sharing added in section 24.2)*, accounts, telemetry, crash reporting services.
- A main document window or drag-and-drop UI.
- Standalone PDF preview operation *(Quick Look covers it; docked Finder Preview added in section 25.1)*.
- Windows and Linux.

## 20. Version 2.0

The owner approved this complete scope on 2026-11-01. These requirements
supersede conflicting v1 restrictions above. They describe acceptance targets,
not evidence that a feature has passed verification. See ADR 0043.

### 20.1 Organization

Finder's Organize action processes loose regular files directly inside selected
roots. An initial policy and proposed changes require confirmation. Subsequent
runs may create categories and move files under that approved policy, using
existing subfolders without restructuring them. Moves stay inside the same
root and volume; symlinks, packages and special entries are not traversed.
Only opaque generated filenames are renamed; descriptive names remain.

Classification uses bounded image, PDF, text and supported document content,
representative video frames and metadata, and audio tags. Analysis stays local.
An unavailable model or uncertain classification leaves the file unchanged with
a visible reason. Model responses are proposals, never filesystem authority.
Category identifiers and name components are validated before mutation.
Explicit classification corrections are retained for later runs, without
claiming model fine-tuning or inferring rules from unrelated Finder moves.

Watching is a separate opt-in from Finder folder access. Event-driven watchers
wait two minutes for new files and confirm stable writes before processing.
They reconcile on startup, serialize each root, suppress self-generated work,
and do not immediately reorganize files restored by Undo. Each root can pause.
Recent organization results show old and new paths, support old-name search,
classification correction and batch Undo.

Moves use the existing commit gate, naming serialization and file coordination.
They verify source and destination identity immediately before committing and
record durable intent before moving, followed by completion. Startup reconciles
unfinished intents without overwriting or guessing ambiguous identities.
Undo removes only directories created by that batch, still having the recorded
identity and now empty. Existing history remains readable.

### 20.2 Batch and document editing

Photo editing accepts multiple still images with a file list and per-file edits.
Applying adjustments to selected images is one session Undo step; subsequent
edits remain independent. Source stamps and save policies are never copied
between images. Automatic enhancement analyzes each source separately. Only
the selected source and bounded previews remain decoded. Existing RAW, HDR,
animation and multipage protections continue to apply individually.

The video editor accepts multiple sources and source-referenced segments.
Import, split, delete, duplicate, reorder and segment adjustments use the same
source/time mapping in preview and export. Initial output canvas and frame rate
come from the first source; other dimensions fit with letterboxing. Silent
segments contribute silence even when only later sources have audio. All source
identities are checked before final commit. Joined output is always Derived,
and HDR, alpha or metadata changes are disclosed before saving. Existing
single-source payloads remain readable. Multitrack editing, transitions and
subtitle editing remain outside this release.

PDF Edit Pages accepts one PDF, ordered page selection, deletion, and session
Undo/Redo. Empty or unchanged plans cannot save. It follows the existing output
mode, with `_edited.pdf` for Derived names. Source identity and document
permissions are checked; surviving annotations, form values, outlines and
internal destinations require output verification. This adds no PDF text editor.

### 20.4 Verification and release

Implement independent output and recovery checks, actual Finder/Services flows,
every UI language, light/dark, keyboard and accessibility behavior. Measure
photo preparation/interaction/memory, video preparation/seeking/export, and
watcher idle load against the same baseline fixtures on the available Mac.
Do not claim speedups that measurements do not establish.

Run build, strict lint and device tests. After integration, three fresh
GPT-6.1 Sol/high reviews cover features/UI/specification, output/safety/concurrency,
then the corrected complete diff and physical evidence. Fix reproducible,
material defects; do not add speculative machinery for low-impact hypotheticals.
Version 2.0.0 uses build 6, the existing signing identity and disabled Actions.
Publish a tagged-source signed DMG, checksum and verified GitHub release.
Earlier VoiceOver and macOS 26 VM exclusions do not extend automatically; if
these checks remain unavailable, seek a specific decision after other work.
For v2.0.0 only, the owner explicitly excludes actual VoiceOver reading and
navigation from mandatory acceptance on 2026-11-01. They remain unverified,
not passed. The macOS 26.6.2 VM smoke check was completed and is not excluded.
All other release requirements remain in force (ADR 0044).

## 21. Version 2.1 stabilization

Version 2.1.0, build 7, prioritizes target-size compression, conversion and
complete UI verification. Custom 10 MB means at most 10,000,000 bytes.
Compression keeps the source format and dimensions first, then uses permitted
palette reduction and downscaling. An unmet limit is a failure, never success.
Conversion success does not promise a smaller file. Already-satisfied inputs
and outputs that cannot shrink remain distinct skipped outcomes.

### 21.1 Compression and feedback

Remove redundant PNG encoding, decoding and full-frame candidate retention.
Keep explicit working memory within its existing budget; do not trade away
16-bit precision, HDR, profiles, frame timing or alpha for speed. Optional lossless
optimization and target-size success are separate facts. Explain any skipped
optional step without implying that a verified compressed output was not
created. Show the actual processing phase and elapsed time, and check
cancellation within expensive pixel work. Image compression owns its downscale
and animation frame-rate preferences. Migrate absent image preferences from
the previously shared video preferences without changing saved behavior.

Before and after measurements use identical Release builds, machine and
12/24/48 MP photograph-like, text, transparency and gradient fixtures, with
three runs per side. The initial latency thresholds were ten seconds for 24 MP
and thirty seconds for 48 MP. The owner subsequently requested completion in
a few seconds; reaching the initial thresholds alone no longer establishes
the requested speed. The owner accepts resident memory around 1.56 GB,
including the observed candidate-6 peak of 1,567,784,960 bytes (ADR 0048).
This does not authorize an unlimited increase or a larger working budget.
The owner subsequently authorized quality and resolution reductions when
substantial size savings require them, and requested a balanced result rather
than exhaustive quality-first search (ADR 0049). Avoid unnatural colors,
damaged text/edges or transparency artifacts. Keep source protection, profiles,
metadata and higher-precision/HDR contracts. Measure completed outputs;
skipped work and failed attempts are not speedups.

### 21.2 Activity comparison and retry

For retained failures and questions, Activity keeps bounded, session-only
request and settings snapshots with per-item source identity, actual sizes,
dimensions and applied image changes. Persistent history and authenticated
Finder request URLs stay unchanged.

Eligible still images in a retained batch offer side-by-side source and
output comparison, synchronized zoom/pan, Fit and 100% views, actual sizes,
reduction, formats, dimensions and quantization/downscale disclosures. Never
recompress for comparison. Replace mode reads the original from its recorded
Trash location without restoring it. Revalidate source and output identities;
missing or changed files report why comparison is unavailable. Animated and
multipage output cannot be represented as a single-frame comparison. PDF
conversion creates a document and does not offer static-image comparison.

Retry applies to failed image/video/audio compression and conversion, and PDF
compression. Exclude successful, skipped and explicitly cancelled items.
Snapshot the original options and settings, allow target-size changes for
size-limited compression, and create a new batch. Check input identity and
prevent duplicate concurrent retries. A changed or missing input requires a
new selection; no implicit use of a different file at the same path.

### 21.3 UI and release acceptance

Inspect every panel and settings page, Activity, Welcome, editors, ZIP browsing,
organization and Finder/Services entry points. Verify every UI
language, light/dark, minimum/normal sizes, long names, empty/loading/error and
disabled states and keyboard focus. The editor action row uses
consistent native controls without duplicate menu indicators or glass layers.

Run build, strict lint, device tests, signed Finder/Services operations and a
macOS 26 VM smoke check. Three fresh GPT-6.1 Sol/high reviews cover compression
and performance, UI and the new result actions, then the corrected complete
diff and evidence. Fix material reproducible defects before publication.
The owner explicitly removed VoiceOver support and verification from v2.1
onward on 2026-11-02 (ADRs 0047 and 0048). This supersedes earlier VoiceOver
requirements; support is not claimed and speech checks are not release gates.
Preserve existing native semantics and labels, and distinguish unverified
speech checks from successful tests.

Retain the existing signing identity and disabled Actions. Publish a DMG built
from the final tag with its SHA-256 and release notes, verify installation and
settings/history compatibility, then anonymous downloads and latest-release
resolution. No unperformed check is recorded as passed.

## 22. Version 2.2 media downloads

Version 2.2.0, build 8, retains MIT for MacEase source, Apple Silicon and macOS
26 or later. Existing compression and conversion engines remain unchanged.
Intel support, older macOS, browser cookies, login integration, DRM removal,
and recording currently live streams are outside this release. Public live
archives use the ordinary download path. Website changes can prevent extraction;
never promise every site works. Sites decide availability: login, age and
subscription walls, DRM, regional restrictions, removal, 403 refusals, 429 rate
limits, expiring CDN tokens and redesigns that break the pinned extractors until
the next release end a download with that reason. MacEase does not retry around
them, fake an origin, or reach LAN, intranet or proxy-only sources. Known
limitation: helpers connect directly and ignore system proxies, so a network
that allows web access only through a proxy cannot download.

Failure reasons are distinct, in every UI language: login required, region
restriction, refusal, rate limit (HTTP 429, with advice to wait before retrying),
network failure, unsupported site or URL,
unavailable format, private or local address, a streaming format MacEase does
not download, DRM protection, a stream part that could not be downloaded, a
gallery that is not found or cannot be read,
and a URL that is not a single gallery. Any other tool failure reports its exit
status.

### 22.1 Finder and download window

A top-level **yt-dlp…** action appears for folder backgrounds and exactly one
selected folder. The background target or selected folder is the destination.
Mixed selections and multiple folders do not expose the action. The authenticated
run request and host validation remain mandatory; the extension performs no
network work. Finder Services provides the same operation where applicable.

Explicitly opening yt-dlp makes the download window key and focuses link
entry. Reuse a window targeting the same folder, preserving the draft and
pending rows. Open separately for another destination or while a sheet is
attached. Returning through Finder preserves the previously focused
control, including an in-progress name edit (section 5).

Accept public HTTP(S) links separated by whitespace or by a comma immediately
before the next HTTP(S) scheme. Normalize scheme and host, preserve other
URL bytes and reject credentials and malformed escapes. Deduplicate links,
report invalid entries by position and analyze valid ones. Pasting multiple
links into an empty field or dropping links starts analysis. Return or
**Analyze** (⌘R) analyzes a draft. Clear the field when links enter the queue.
New input preserves existing rows, checkboxes, names and trims. Return in the
empty URL field starts the checked downloads, or does nothing if none can
start. The trailing × removes just that pending row. Down Arrow from the empty
field focuses the list. Arrow keys navigate, Space toggles a checkbox, Delete
removes the highlighted result and ⌘L returns to the field. Return in a name
editor commits the name. Pending rows live only in this window (ADR 0124).
Keep failed analysis links in input order, including playlists that returned
no available items. Retain their original numbers when earlier results are
removed or downloaded. Retry one row or press ⌘R with
an empty field to retry all failures. Removing a failed link with × or
Delete frees its slot and excludes it from retries. Preserve successful
rows and edits. Switching between media and images restores the remaining
links ahead of the draft.
During analysis, editing or dropping links adds work without cancelling earlier
requests. Analyze at most two URLs at once across windows, separately from the
two transfer slots. Allow 100 distinct pending or listed input URLs per window.
Show completed rows in input order as they arrive. **Stop Analysis** restores
unfinished links ahead of any unsubmitted text. **Clear Results** never clears
downloads.
The idle state offers **Paste Links from Clipboard** when applicable. Results
list each source with a checkbox, host, duration, largest dimensions and playlist
status. Options choose Video, Audio Only or Images; video/audio expose the
matching format, resolution and subtitles (Images uses section 24.1); the footer shows the destination folder. Choose… replaces that
folder for this window through a directories-only open panel; batch planning
revalidates it as a non-symlink directory. Playlist entries require
explicit selection before download.

Click a title to edit its base name. Return or moving focus commits the edit,
Escape cancels it and clearing the field restores the source title. Show the
format or folder indicator separately. Keep the source title as a tooltip.
Capture names with each selection for download and retry. Do not persist them
as preferences.

For videos of known length, offer **Trim…** in each result row. Allow time
entry, dragging the ends of a section, splitting, deleting and resetting.
Apply selects that row and captures up to eight chronological, non-overlapping
sections of at least 0.1 seconds each. A continuous full selection clears
the edit. Keep edits for retries, never as preferences. Show the edited
duration and MP4 extension. Leave the format and subtitle controls in
effect for unedited rows only. Audio Only ignores video edits.

Download removes only submitted rows, preserves unsubmitted text and lists each item
from JobCenter progress: queued, downloading or converting with progress, done
with Show in Finder, cancelled, or failed with the one-line Activity reason and
Retry. Retry resubmits only that failed, non-cancelled item. Closing the window
never cancels downloads. Each row shows its own result as soon as it finishes,
including dimensions and codecs when available. Users can open Activity for
progress. Failures and questions open it automatically (section 6).
Both windows share one retry per selection. An answer in Activity updates
the same download row with progress and the verified result. Declining or
dismissing a download question marks the row cancelled.

Once transfers in the window finish, **Rename Downloaded Files…** opens a
preview of saved video and audio rows in **Download Order** with **1, 2, 3**
selected. Exclude galleries and unrelated files. Show the number of subtitle
files that will also change. Use the saved subtitle language and format
even if only the media was renamed. Skip ambiguous hard links when tracking
renames across an active batch. Commit through FileCommitter
even in Edit Name mode. Undo restores or skips each companion group together.
Update open rows and **Show in Finder** from committed moves and actual restores,
including restores followed by a history save failure.
Independent invocations retain their own destination and draft. Native controls,
lightweight tables and standard title bars follow Finder and Safari conventions.

Start with Video and Original Format for all three modes. Remember changes to
the tab, separate video and audio formats, audio quality and subtitle file format
immediately. Images always keep their original format. Other open windows keep
their own settings. Never store URLs, destination, resolution or subtitle language
as panel preferences. Reset All Settings restores the defaults.

Analysis runs extraction without simulating a save. Reuse format selectors
within that analysis only. For a standalone page or a playlist entry with
its own URL, check requested subtitles and resolution during transfer
without a separate subtitle probe. Compare the page URL before fetching
the media. Confirm the page URL and extractor ID again before saving.
Refresh positions on shared playlist pages at download time (ADR 0117).
Selections from one page in a batch share the lookup and at most one
retry for a network failure or timeout. If only some selected entries
resolve, keep those entries and retry when a transient failure accompanied
the missing ones. Do not retry for missing unselected entries. Each transfer
still checks the selected ID and page. A new batch refreshes positions again.
A staged original may reuse its packet count across a rename if device,
inode, size and modification time still match. Decode the entire file and
check its identity again. Count converted or modified files independently.

Default to the best available source format. Use one yt-dlp selector per
entry for analysis and transfer, including redirected posts. Exclude
unfetchable, protected and unplayable renditions. Use the same reachability
checks in both phases. Rank healthy formats ahead of `DAMAGED` or strongly
deprioritized ones for both video and audio. Rank video by height within
the selected limit, then frame rate, HDR or high bit depth, quality and
bitrate. Choose the soundtrack before applying the video height limit.
Rank audio by language and role before bitrate. Prefer original over dubbed
or descriptive tracks when available. Reuse embedded audio at a lower
resolution only when its known language, role, preference and health match.
Otherwise use the selected soundtrack even if it comes from a higher
resolution rendition. Exclude unrelated music tracks on TikTok
and Douyin when a playable video is available. Video can be silent. Audio
Only reports missing audio and suggests Video. Also offer MP4, MOV, MKV, WebM,
original audio, M4A, MP3, Opus, WAV, AIFF and FLAC.
The Format menu groups No Re-encoding (Original Format, MKV, which keeps every
video, audio and subtitle track, converting each MP4 timed-text track to SRT and
refusing before conversion when a track has no Matroska form, such as TTML) and Converts If
Needed (the rest). M4A and MP3 offer Quality: Standard (256 kbps AAC or VBR
MP3 at quality 0), 128, 256 or 320 kbps. Opus offers Standard (192 kbps),
128 or 256 kbps because mono Opus cannot use 320 kbps. Show Standard
for Opus if the remembered quality is 320. Apply bitrate only when encoding.
Hide source video dimensions in Audio Only and show the saved audio file size.
Warn that uncompressed WAV and AIFF can be larger than the source. When
selected items share no resolution, a caption says each downloads at its best.
Resolutions come from available source formats whose DRM status is clear;
renditions marked protected or possibly protected are never offered or chosen.
Without a format list the page is its own rendition. A page marked protected
(as extracted, before yt-dlp copies the chosen format's mark onto it), or with
no clear rendition, is refused at analysis; transfer applies the same
rule, so a page marked possibly protected downloads from its clear renditions. Disclose required re-encoding;
never silently change requested quality or format. Subtitles default off; select
language, authored or automatic captions, and SRT or VTT sidecars. Only
languages with a WebVTT or SRT track are offered.

Dropping browser links onto the window appends HTTP(S) URLs and analyzes them.
On opening with an empty URL field, the window asks the system whether the
clipboard probably holds a web URL without reading it; only then does it offer
**Paste Links from Clipboard**, which reads and analyzes the text when clicked. After an
analysis, rows show the source's thumbnail: HTTPS-only URLs without credentials,
fetched by the bundled Python through the same socket guard as the download
helpers (no cookies, no proxies, HTTPS redirects only), at most 4 MB and 30
seconds each. Fetch up to four visible thumbnails at a time. Display finished
images immediately and keep them on timeout. Ignore oversized URLs individually.
Decode to 320 pixels and keep at most 64 in memory per window. Prefer evicting
offscreen images. Cancel a batch once none of its unfinished rows remain visible.
Failed thumbnails keep the placeholder. The guard checks the address each
connection actually uses, on the first request and every redirect (ADR 0096).

Allow two transfers and two postprocessing jobs concurrently. Hand off each
download only after a processing slot becomes available. Native HLS/DASH
transfers may fetch up to four fragments concurrently per download. Cancel
stops child processes and removes uncommitted staging. Retry only failed selections, never successful or
explicitly cancelled ones; resolve fresh media URLs from the original page: the submitted URL for
standalone and shared-page selections, the entry's own page for other playlist
entries. For a standalone vt.tiktok.com or vm.tiktok.com link, skip the second
redirect when analysis returns an HTTPS www.tiktok.com video page whose video
ID matches the selection. Keep the submitted link and verify the page and ID
again during transfer. A nested list with a distinct page resolves there. Shared nested
lists retain each level’s yt-dlp position, including unavailable siblings. An entry is on a shared
page when its page is the playlist's, the submitted URL, or another listed
entry's, counting entries analysis skips. When yt-dlp exits with an error but
prints a complete playlist, analysis lists the available entries and leaves out
the unavailable ones; any other failed analysis reports its reason.
Completed downloads support Show in Finder and Undo through normal history.

### 22.2 Runtime and file safety

Bundle source-distributed Unlicense yt-dlp 2026.12.12, a private Python runtime, EJS and a
source-built QuickJS-NG 0.18.0 runtime. EJS 0.9.0 runs only through that explicit
runtime, without remote components or automatic fallback. Do not link the stock
CLI or `quickjs-libc`. The solver CLI reads only its caller-selected input script
before evaluation, exposes `console.log` and ordinary language/base64/clock
intrinsics, and rejects every module load. JavaScript cannot access files,
environment variables, processes, workers or the network. Gate the media build
and package test command with real denied-I/O probes and a global allowlist.
This is an API boundary, not an OS sandbox or a CPU/memory limit. Solver temporary
files stay in per-request staging and are removed on completion or cancellation.
QuickJS-NG needs no JIT entitlement. Disable unused CPython C extensions
(`_tkinter`, `_ctypes`, `readline`, `_curses`, `_curses_panel`, `_sqlite3`,
`_lzma`, `_uuid`, `_zstd`, `_dbm`, `_ndbm`, `_remote_debugging`, and
subinterpreter modules), omit unused GUI/bootstrap/test/CLI stdlib packages
(`idlelib`, `tkinter`, `turtledemo`, `ensurepip`, `pydoc_data`, `unittest`,
`_pyrepl`, `venv`, `curses`, `dbm`, `sqlite3`, `ctypes`, `xmlrpc`, `wsgiref`,
`pydoc.py`, `doctest.py`, `pdb.py`, `turtle.py`) and `certifi/tests`, and link
Python against shared OpenSSL 3.5.10 (`libcrypto.3.dylib` and `libssl.3.dylib`
in `media-tools/lib/`) rather than embedding duplicate static `libcrypto` archives
in `_ssl.so` and `_hashlib.so`. Bundle source-hash-checked bytecode for modules imported during yt-dlp
startup, extractor discovery and YouTube extraction, retaining all required runtime sources and
extension modules. Launch Python with isolated imports and
bytecode writes disabled. Never depend on the user's Python or Homebrew.
Bundle FFmpeg and ffprobe 9.0.3 with dav1d 1.5.5 for AV1 decoding. Run FFmpeg
and ffprobe as independent processes, built without GPL or nonfree
features, for downloading, merging, converting and repairing newly downloaded
media, local MP3 encoding under section 23, and decoding unreadable local
inputs into a staged intermediate under section 25.3. Their required LGPL
dependencies share this narrow exception.
MacEase source remains MIT; third-party executables retain their own licenses.
Strip debug and local symbols from media/audio native helpers before signing,
while preserving external symbols and all executable sections. Keep audio model
files unchanged and hash the signed helpers in their runtime manifest.
Pin source versions and hashes, provide notices and corresponding source/build
instructions, sign nested executable code, and update tools with app releases.
No runtime self-update, arbitrary user arguments, plugins or user configuration.

Use executable URLs and argument arrays, never a shell. Validate untrusted URL,
metadata and output-name boundaries. Never fake a geographic origin
(`--xff never`); a regional refusal is final. Downloads reach only globally
reachable addresses: the helpers refuse any socket connection to a loopback,
private, link-local, shared, multicast or other special-purpose address,
whatever the URL, redirect or DNS answer, and connect without system proxies.
LAN and intranet sources are unsupported (ADR 0096). FFmpeg and FFprobe open downloaded
media, including inside yt-dlp's merges and fixups, only as self-contained
local files with a fixed demuxer list, and never fetch from the network;
yt-dlp uses its native downloaders, including for AES-128 HLS, and analysis
refuses sources offered only over protocols those cannot fetch (RTMP and
similar, and HLS whose manifest uses an encryption method other than AES-128,
such as SAMPLE-AES) with a specific reason; yt-dlp's FFmpeg downloader refuses
every transfer it is handed (ADR 0097). Keep resolved URLs and download requests
session-only and omit credentials or query strings from logs. Downloads are
explicit network requests, not telemetry.

Stage on the destination volume outside the user's folder. Verify media and
subtitle outputs before a coordinated no-overwrite commit. Collision numbering,
crash cleanup, cancellation and durable history apply. Newly downloaded files
must never replace existing user files, regardless of the transform output mode.

Treat edited names as untrusted base names. Replace control characters and
path separators, trim surrounding whitespace and dots, and bound the UTF-8
length to 170 bytes at character boundaries. Derive the extension from the output and
use the same base for subtitle sidecars. Keep source attribution separate.

For MOV, copy H.264, ProRes and stable HEVC video with the QuickTime
`hvc1` tag for HEVC. Convert other video using the MP4 encoding rules.
Copy AAC, ALAC and 16/24-bit signed integer PCM audio, otherwise encode AAC.
Verify the output video codec, HEVC tag and presence of the selected audio.
For MP4, copy H.264, HEVC or AV1 video when compatible. Normalize copied HEVC
with `hevc_mp4toannexb` when needed for `hvc1`. Retry as `hev1` if the stream
requires in-band parameter sets. Compare each VPS, SPS and PPS separately.
Ignore identical repetitions within and across keyframes.
An unedited, self-contained, fast-start MP4 with one H.264 video track and
at most one AAC track may keep its bytes. Require the usual packet counts,
full decode and identity checks. Use the normal conversion path for merges,
extra streams, chapters or uncertain layouts.
If conversion is required, encode 10/12-bit, PQ or HLG video as HEVC Main10
with VideoToolbox and `p010le`. Use H.264 for other conversions. Preserve
variable frame timing with `-fps_mode passthrough -enc_time_base:v demux`.
For a source time base of 1/N, use N ticks per second in the MP4 video track
so the final sample duration rounds in source ticks. Retain known color
primaries, transfer function and matrix tags. Report
dimensions and codecs probed from the verified final output.

When video and audio arrive separately, scan the two inputs for packets
in parallel. Both must pass before conversion.

Local conversion strictly decodes every source audio and video track in the same FFmpeg run that writes the converted file. Show decode progress, require packets in every audio and video stream, and apply only the verified tail repairs in §23.3. Verify the resulting file independently before publication. A single audio stream kept in place needs only the final decode.

Images refuses Picarto channel galleries. MyPortfolio needs one project path and WallpaperCave needs an individual wallpaper ID before enumeration.

Audio Only’s Original Format saves lone Opus as Ogg Opus with the .opus extension, packet-copying from WebM or another container when necessary. Preserve the decoded sample count when copying Opus from WebM or Matroska. A lone AAC or ALAC track in an MP4-family container gets .m4a. Other lone audio files keep their downloaded container and extension. For mixed inputs, copy the first audio stream into a compatible container without re-encoding.

Explicit Opus copies Opus packets with the same timing rules as Original
or encodes other audio with libopus. AIFF copies signed 8-bit or big-endian
signed 16/24/32-bit PCM and converts other audio to 24-bit big-endian PCM.
Verify the container and single audio stream before saving either format.
All audio-only conversions map the first audio stream. Its codec determines copy, encoder and bitrate settings regardless of another track’s default flag.
When one input has a single stream already matching the requested M4A
(AAC or ALAC), MP3, Ogg Opus, FLAC, integer PCM AIFF or PCM WAV format,
keep its bytes and normalize
the extension. Verify the container and codec before taking this path.
Require the same packet count, full decode and identity checks as Original Format.

For Video, place the selected soundtrack first when merging. Original Format
and MKV mark the first audio track as the only default when remuxing, keeping
other track dispositions. For a single Original Format video, correct
conflicting or missing defaults only when it has multiple audio tracks.
For MP4, M4V and MOV, change only the audio tracks’ enabled bits in the
staged file. This preserves cover art, chapters and arbitrary metadata
without exporting every tag to JSON. For supported Matroska files, remux
all streams without re-encoding. Verify the stream types in order, chapter
count and audio default before saving.

Measure inactivity only while the Mac is awake. Analysis allows 60 seconds without output on either pipe; gallery route lookup and the streaming repair packet listing allow 30. Local packet counting reads the entire file before emitting JSON and has no inactivity deadline. Transfers allow 60 seconds without a tool line on either pipe or a change in the set, size or modification time of regular files anywhere in the item’s staging directory. A reported yt-dlp download sleep extends that deadline by the announced duration. Conversion, repair and full decode allow 60 seconds without either advancing FFmpeg output time or the same staged-file activity. A timeout fails only the stalled item. Cancellation remains available throughout.

Explicit DRM errors, HTTP 401 and HTTP 404/410 report protection, required sign-in and missing media respectively. Activity and the panel use the same localized reason and selected title.

Refuse items with a positive section start or any specified section end during analysis. A zero start without an end denotes the full episode. Native transfer does not acquire partial videos. Independently published short videos remain eligible.

For local trimming (ADR 0119), disclose the full temporary download before
applying the edit. Check the ranges again against the staged video. Allow
up to half a second of rounding at the reported end of the source. Encode
the retained sections as a single MP4, with AAC when audio is present.
Omit subtitle sidecars and include embedded subtitles, chapters and extra
tracks in the existing omission decision. Verify the output tracks and
duration before publishing the file.

Before downloading MP4, MOV or WebM, explain that only the first video and audio
tracks are retained. Inspect both staged inputs before merging separate video
and audio, excluding only the audio donor's superseded primary picture.
If conversion would discard secondary audio, alternate video, embedded
subtitles or attachments, apply the stream omission policy before merging.
When confirmation is needed, retain the files without occupying a download
slot. Activity offers one decision per distinct set of omissions in the batch.
Closing the window preserves the choices. Continuing resubmits the
identity-checked files for conversion. Declining discards those downloads
without saving them. Report omitted kinds on the resumed result. Requested
sidecars remain independent.

Analysis emits only the page fields, rendition fields and caption extensions used for selection. Project allowed keys directly from yt-dlp’s resolved records before serializing JSON. Each submitted root has one 512-slot budget shared across all nested lists, including unavailable entries. The 32 MiB subprocess limit remains in force.

Strict download verification and repair run in the processing slot before the shared history commit gate. Capture the destination directory identity before verification. Carry it and the verified staging file’s identity, size and modification stamp into coordinated publication and check them again immediately before its exclusive move. Section 3.5 otherwise applies unchanged.

### 22.3 Measured progress and updates

Open Activity on demand for progress and automatically for failures or
questions (section 6). Closing it leaves jobs running. Show completed batch
count separately from current-file stage progress. Use actual bytes, frames/media time, pages or known
work units. Unknown totals and compression searches show an indeterminate bar
and the actual phase; elapsed time and maximum attempt counts are not completion
fractions. Phase changes reset stage measurements and ordered snapshots reject
stale delivery. Only verification and final commit establish batch completion.
HatchZip retains its existing pause/recovery semantics.

The update API remains GitHub; menu and notification actions open the localized
official download page. Migrate persisted release links. Other native media processing is not replaced by FFmpeg.

### 22.4 Acceptance and publication

Verify real Finder/background/Services entry points, per-window destinations,
URL analysis, playlist choices, formats, subtitles, retry, cancellation, Undo,
name collisions, invalid inputs, permissions, disk-full and interrupted transfers.
Use fixed HTTP fixtures for MP4, separate streams, DASH and HLS, plus public
YouTube, TikTok and another extractor. Record site-specific restrictions honestly.
Verify on-demand progress, immediate dismissal of successful jobs,
determinate/indeterminate stages, parallel events, preference migration and
official-site update actions.

Run build, strict lint and device tests, UI-language and light/dark window
checks, keyboard operation, macOS 26 VM checks, and independent fresh review.
Preserve the existing signing identity, settings/history and disabled Actions.
Publish from the final v2.2.0 tag with signed DMG, SHA-256, release notes and
required third-party source. Check final-DMG installation, anonymous downloads,
latest-release resolution and the website's matching download information.

## 23. Audio preservation and timeline stabilization

### 23.1 Audio extraction and MP3 output

Extract Audio starts with **Extract Original Audio**. It selects a compatible
copy target (AAC/ALAC in M4A, MP3, FLAC, Vorbis, Opus, WAV or AIFF), ignores
encoding bitrate preferences, and never falls back to encoding. Unsupported
codec/timing combinations fail explicitly. Source files are always retained.
Existing explicit format choices and recorded operations remain readable.

New audio settings use MP3 CBR 320 kbps (VBR quality 0 when selected),
AAC and Vorbis 256 kbps, and Opus 192 kbps. Preserve stored values.
Reject unavailable explicit extraction rates before creating the output.
Check known channel and rate constraints before staging a fallback.
Lossless extraction ignores the bitrate preference. When decoded audio
has no declared depth, write 24-bit PCM or lossless samples. Keep the
precision checks for declared bit depths. The MP3 compression threshold
in section 8.3 still applies to fixed rates and size targets.

Raw ADTS can carry AAC-LC packets with an explicit absent-SBR extension.
Require continuous timestamps and representable boundaries for a raw
copy. Preserve delays, gaps and trims by encoding the audible timeline
when needed. This exception applies only to
the AAC format choice. Extract Original Audio always retains the copy rule.

All local MP3 encoding uses the existing pinned FFmpeg/libmp3lame executable
through a bounded PCM pipe. The original application code stays MIT; no LGPL
implementation is copied or linked into it. Keep separate notices, matching
sources and build instructions. Do not add gain, normalization, pitch, channel
mixing or repair to extraction. Explicit Normalize retains its requested gain.
Keep CBR/VBR preferences, supported bitrates and encoder delay/padding.
Write the Xing marker on the LAME seek header so AudioToolbox reads
the frame count for CBR as well as VBR. Preserve the encoded packets.
Omit source descriptions under section 3.5. Cancellation terminates the
encoder and discards staging.
Missing tools fail explicitly; there is no old-encoder fallback. Native app
builds resolve their bundled tools. Command-line package clients may select a
runtime directory with `MACEASE_MEDIA_TOOLS`; make test and benchmarks supply
the pinned repository runtime.

Decoded PCM from AVFoundation tracks uses the richest decodable layer of the
track description, so HE-AAC SBR and parametric-stereo output rates and channels
drive every encoder and timing check. A decoded buffer whose rate or channel
count differs from the description fails instead of being retimed or dropped.
For HE-AAC, discard decoder padding past the earlier of the edited audio
track end and the requested range end, measured at the output sample rate.

### 23.2 Shared timeline interactions

Video and audio use yellow retained ranges with draggable 12-point chevron end
handles and a resize cursor, a white playhead with a ruler knob and a pink hover
skimmer that labels its time. Rounded clips sit under an `m:ss` ruler with minor
ticks; trimmed-away media is dimmed. Video skimming previews silently;
leaving restores the committed playhead and playback takes precedence. Audio
shows a progressively decoded waveform; video clips add a teal waveform lane
under their thumbnails, decoded once per source in the background (MP4/MOV and
the in-house Matroska/AVI decoders alike; silent sources show none). Fades draw
as shaded ramps at clip or selection edges.

Transport controls offer Loop Playback (the whole output in the video editor, the
selection in audio trim) and J/K/L shuttle: L plays forward and doubles the rate
on each press up to 8×, J does the same in reverse, and K pauses. Rates above 2×
are muted in both windows; rates are limited to what the item supports. When
AVFoundation cannot play an item in reverse, J steps back one
frame (video) or one second (audio) instead. The current non-1× rate is shown. Click commits the playhead. Command
plus wheel, pinch, the zoom slider and Command plus/minus zoom around the pointer;
Fit restores the whole timeline. Ordinary scrolling pans. Only visible content
is drawn, including waveform refinement at higher zoom.

Handles snap within eight screen points of the committed playhead or segment
boundaries; Option bypasses snapping. Set Start/End at Playhead is also available.
The audio trim window types boundaries as `m:ss.sss`, `h:mm:ss.sss` or seconds.
Unparsable entries are outlined and disable Trim; ranges that would invert are
not applied. An untouched field never re-commits its rounded text, and Trim
commits pending typed boundaries before it runs.
Video endpoints resolve against actual source frame times; audio endpoints
resolve to samples. A drag snapshots its original range and time scale and is
one Undo action. Preserve split, delete, duplicate, reorder, multi-source editing,
speed mapping and numeric inputs. Mutation closures edit a local value before
publishing it, avoiding nested exclusive access to observable state. Closing
cancels waveform, trim and seek work, stops playback and removes preview staging.

### 23.3 Download feedback and verification

Show offered video dimensions, excluding storyboard and audio-only streams from
resolution choices. A single offered resolution must be understandable without
inventing smaller source formats. Settings remain usable at the minimum size
in every UI language and both appearances. Missing HLS/DASH fragments fail instead of
publishing a shortened result. Strict decoding remains mandatory. A narrowly
recognized trailing empty H.264 type-zero filler may be removed by packet copy
only after a strict failure, with identical retained packet hashes and times
and a successful complete decode afterward. After a strict failure, a staged
MP4 with one 48 kHz stereo AAC-LC track may also have up to four exact
trailing LFE+LFE2 padding packets replaced with equal-size stereo silence.
Keep every other packet byte, every sample offset and all timing. Verify packet
hashes and timestamps and decode the complete copy before replacing the staged
file. Other corruption remains an error.

### 23.4 Verification and delivery

Audit every operation group for unintended transforms, source protection,
preview/export consistency, configuration isolation, cancellation and Undo.
Record existing proof, new findings, actual checks and unverified behavior.
Keep independent MP3 quality/bandwidth/duration/channel/tag tests while replacing
the obsolete encoder, and test trim through the real app model. Build, strict
lint, device/package tests, app tests, physical interaction checks, layouts in every
UI language, light/dark and macOS 26 smoke checks remain required. Fix
material review findings without weakening acceptance.

The owner superseded the earlier commit-only delivery on 2026-11-05 with
the v3.0.0 implementation and publication described in section 24.
Preserve the existing signing identity and disabled Actions.

## 24. Version 3.0

Version 3.0 retains the original-file, staging, verification and Undo contracts.
The owner authorizes logical commits, pushing and a new signed GitHub release
after verification. Release acceptance is recorded separately from implementation.

### 24.1 Acquisition

One **yt-dlp…** window groups Video, Audio Only and Images without
per-site Finder entries. Video/audio use yt-dlp. Images uses gallery-dl 1.32.20
as a separate, unmodified GPL-2.0-only CLI with its license and matching source.
No GPL implementation is copied or linked into MacEase's MIT source.
Pin every runtime dependency, disable user configuration, plugins, credential
discovery and self-updates, and retain the existing verified no-overwrite
commit path. Public URLs only; no login or DRM circumvention.

All three modes share link intake and inline naming (section 22.1). An
edited name sets the gallery folder name. The enclosed images and source
record keep their own names.

Image acquisition accepts direct posts/albums with 1–512 images. Analyze with
`--dump-json`; reject errors, child-gallery/recursive records and excess images.
Profile and collection crawling is unsupported: before any page is fetched,
the pinned gallery-dl names the URL's extractor offline from its own registry
(the extractor class's module and subcategory, never a host-derived instance
name, so direct image links pass), and only routes in a reviewed allow table
of single posts, albums, images and gallery folders pass; every other route,
including profile media tabs, is refused (ADR 0100). A Flickr album route needs
an album ID. A test fails when the pinned registry's routes change, until the
table is reviewed. Gallery-dl error records keep their own reason. Validate
decoded images before publishing a new folder. Its `MacEase Source.json`
records source page URL, retrieval time, tool and filenames. Recorded links
keep query and fragment only for pages a site-specific extractor recognised;
direct files and yt-dlp's generic results are recorded without them.
Video/audio outputs store the page URL in
`com.apple.metadata:kMDItemWhereFroms`.

Recorded links are editable metadata and do not establish authorship or authenticity.

### 24.2 Local sharing

**Share with QR Code…** serves 1–20 selected regular files through a temporary
private-LAN HTTP server. The window displays a QR code, file list, expiration,
interface selection and Stop Sharing. Starting sharing is explicit. The URL
uses a cryptographically random 32-byte token, expires after fifteen minutes
and becomes invalid on stop or window close. The window must remain open.
Anyone possessing the link can download during that lifetime.

Only selected files are served by opaque identifiers; arbitrary paths,
directory traversal, uploads and public-interface access are forbidden.
Responses stream with bounded memory. Source changes fail the transfer.
Explain that the receiver needs the same trusted private Wi-Fi or Ethernet
network and HTTP is not encrypted; no cloud service or internet port forwarding
is involved. Android and other devices use their browser without an account.

### 24.3 Local enhancement

Models and inference dependencies are pinned in section 3.7 and bundled with
the app, independently licensed for distribution. No runtime model download,
model-installation UI, Apple Intelligence dependency or media upload is involved.
Missing resources and unsupported inputs fail explicitly. All outputs are new
Derived files through the existing staging/verification/commit pipeline;
originals remain untouched. Cancellation removes unfinished staging.

| Operation | Input scope | Output and execution |
| --- | --- | --- |
| Upscale Photo… | One opaque, 8-bit SDR still, at most 1,000,000 pixels; reject HDR, alpha, animation and multiple pages | Swin2SR Core ML 2× tiled inference; new PNG, no implicit downscale |
| Enhance Audio… / Clean Speech | Known duration up to 600 seconds, mono or stereo | GTCRN; explicitly downmix stereo; 16 kHz mono WAV |
| Enhance Audio… / Vocals and Instrumental | Known duration up to 300 seconds, mono or stereo | Spleeter 2stems; both vocals and instrumental, 44.1 kHz stereo WAVs |

Audio runs locally on CPU with one thread in ten-second segments with one
second of context on either side and bounded WAV assembly. FFmpeg decodes,
resamples, downmixes and pads inputs. Tags are not copied. The output containers
are 32-bit float WAV but the native tools use 16-bit intermediates; do not claim
restored precision. Multichannel or unknown-duration input fails explicitly.
`docs/ai-audio.md` records exact model provenance, independent checkpoint
comparison, rate-metadata correction and frame/timing validation boundaries.

`docs/upscaler.md` records conversion checks and measurements: on an Apple M5
with 24 GB, 1000×1000 input took 134.42 seconds with 1.33 GB RSS. These are
observations, not performance or perceptual-quality guarantees. Enhancement
is a transformation and cannot establish authentic detail. The build-only
pinned conversion environment is created by `scripts/build-upscaler.sh`;
Python, PyTorch and Transformers are not shipped for image inference.

### 24.4 Finding and protecting files

**Find Related Files…** starts from one regular file. Default scope is its
containing folder, with an explicit folder picker to change the scope.
Exact-content matches require equal size, SHA-256 and byte-by-byte comparison.
Similar images use local Vision feature prints with distance at most 0.5 and
are labelled as similarity, never duplicates. Results reveal selected matches
in Finder and never move or delete files. Skip symlinks and package descendants;
surface unreadable or changed inputs.

**Encrypt or Decrypt…** uses official age v1.3.2 through the isolated bridge,
with standard age v1 scrypt passphrase ciphertext, not a custom format.
New passphrases require at least 12 characters and confirmation. Passphrases
are session-only and delivered only through length-prefixed standard input,
never arguments, environment variables, files, logs or history. Explain that a
forgotten passphrase cannot be recovered; clear panel fields on submission/close.

Encryption decrypts the staged ciphertext and compares complete SHA-256 and
byte count before publishing. Decryption completes authentication before
publishing plaintext. Both preserve sources and use collision-safe new names.
Wrong passwords, corruption and truncation must not publish partial plaintext.
Empty plaintext is supported and covered by native round-trip checks and
engine integration regressions.
`docs/encryption.md` records the bridge and interoperability contract.

HatchZip v0.1.10 includes fixes for dot-only paths, hard-linked volumes and output verification
before archive-byte reclamation. Preserve its destructive extraction warning,
durable recovery and existing format scope: no HatchZip RAR or tar.xz support.
[HatchZip](hatchzip.md) covers patch maintenance and verification.

### 24.5 Acceptance

Finish and review interrupted audio fixes before integrating new features.
Run strict lint, package tests, app tests and release build checks. Package
acceptance runs with `--no-parallel` so resource-heavy suites do not starve
time-sensitive cancellation observations; explicit concurrency tests retain
their own parallel work (ADR 0060). Exercise
new windows and real outputs, cancellation, collisions and source retention.
Test sharing authorization and expiry, download isolation and output validation,
encryption interoperability/tampering, and independently verified match results.
Record model provenance and actual enhancement checks without quality claims
unsupported by observations. Check final-DMG installation, signatures,
third-party notices/source, anonymous downloads and latest-release resolution.
Remove only identified regenerable artifacts and stop obsolete app instances
after confirming they have no active work.

## 25. Version 3.1

### 25.1 Finder Preview

Finder Preview is a host-owned panel, not a Finder Quick Look extension. Its
presence follows one saved setting, `finderPreview.enabled` (off by default and
after Reset All Settings), rather than an open or closed panel (ADR 0072).
While the setting is on, the panel docks to the front Finder window whenever
one is visible. It hides when there is no Finder window, when the window is
minimized, hidden or on another Space, and when Finder quits, and it returns by
itself for a new window, a Finder relaunch, a MacEase relaunch or a login.
Closing a Finder window does not turn the setting off. The panel's close
button, Command-W, closing the permission notice window, the Finder command
(section 4.5) and the authenticated `macease://preview` route (section 3.3)
all flip the setting. The menu-bar item also restores an obscured or collapsed
preview (section 6). Escape does not close the panel. Both menu.json and the
menu-bar checkmark follow the setting. Turning it off removes observers and timers, cancels file
inspection, and invalidates pending selection results. An already executing
Apple event finishes or reaches its two-second timeout; its result cannot show
the panel again.

The docked panel is borderless and nonactivating, can become key but not main,
uses normal window level and can join Finder across applications and in
full-screen Spaces as an auxiliary window. It becomes key only when a
control needs keyboard input, so
clicking a button or the player leaves Finder's keyboard focus alone. Clicking
or selecting in text or a rendered page makes the panel key, so a panel lying
over Finder never takes Finder's keyboard focus when the selection changes.
The pane and tab sit flush against Finder without a separate drop shadow.
Match Finder's 16-point continuous outer corners. Fill only the two corner
cutouts at an unclipped exterior joint with a click-through background.
Keep a one-pixel separator on the file-list side, including the left edge
of an expanded inset pane. The separator, directional chevrons and resize edge follow the
physical side in both layout directions.
On attachment, Accessibility identifies the focused Finder window. Its PID,
normal window layer and bounds identify the corresponding CGWindowID. MacEase
keeps that ID until the target changes. Both panels take their frames from
that window's WindowServer record. A mouse press on the title bar or resize
border, or an AX move or resize notification, starts a display link on its
screen. Sampling continues through the drag and for 200 ms after the last
motion. AX focus, destruction
and minimization notifications, workspace events and a half-second visibility
check cover the window lifecycle. Retry focus discovery when Finder has
returned but no visible target was available at activation. Order the panel
on attachment, reappearance or when focus puts Finder in front of it. While Finder is frontmost, each
selection poll also checks that a pane lying over Finder is above Finder's
window and orders it directly above that window only when it is not, without
making it key. Frame changes have no animation.

MacEase never moves or resizes Finder windows: Accessibility only reads them,
nothing sets an Accessibility attribute or performs an action on a Finder
element, and no script sets a Finder window's bounds, position or size
(ADR 0095). Leave Finder's built-in preview and divider untouched. Do not
inspect the native preview area or dock inside it (ADR 0117 supersedes the
placement in ADR 0112).

Use the display containing most of Finder, giving the current display an
8-point margin. Choose the side that fits more of the preferred width, right
on a tie. Allow temporary narrowing to 280 points. Apply 8-point hysteresis
to avoid switching repeatedly near a boundary. Clip the height to the visible
frame and hide the panel when there is no vertical overlap. Convert global
top-left coordinates using the primary screen's top.

**Collapse Preview** reduces the pane to a centered 28 × 72 point tab.
When neither side fits the pane, start with the tab. Place it outside if
possible, otherwise inset it at the right edge. **Expand Preview** can
overlay the file area only when neither side fits. Return to the exterior
when space permits. Reset the collapse choice when the target window changes.

Preferred pane width defaults to 360 points, with a usual minimum of 280 and a
cap of half the visible frame's width. Dragging the edge away from Finder
changes it: the outer edge beside Finder, the leading edge over Finder. A pane
beside Finder stops at the screen edge, so a drag never changes sides;
narrowing a pane over Finder until a side has room puts it beside Finder. Only
a user adjustment saves the preference. Turning the preview off, switching
windows and quitting leave Finder exactly as it is. Launch removes the
`finderPreview.reservations` key that development builds used, without
reading it.

A single compiled NSAppleScript runs on a serial background queue with at most
one request in flight. The script reads the front-window ID and the selection
URL descriptors, validates local file URLs, and detects a front-window change
during the script. Items without a local file URL, including items whose URL
Finder fails to return, are skipped but still counted; a non-empty selection
with no usable item is unavailable. The script
also returns the front window's folder and view mode inside `try` blocks for
the storage bar. Return preview URLs without waiting for sizes. While the
bar has space to appear, a separate reader asks Finder for sizes without
prompting for access (section 25.2). Preview requests Finder
Automation consent only when the user turns it on or chooses Try Again.
At launch, an undetermined consent shows the Automation notice
instead of a prompt (ADR 0068 describes the consent call). While one request is
in flight, only the newest later request waits; it runs next, may ask for
consent if any request it replaced could, and still checks that its window is
current. Turning the preview off withdraws that permission from a waiting
request, so a storage-bar read never asks. The two-second timeout applies only
to selection reads. Refresh on available selection notifications. While the
pane is expanded and Finder is frontmost, check every 250 ms or after one
second for selections of 64 or more items. Avoid queuing redundant polls.
Collapse releases the preview and stops preview reads.
The storage bar can still request its own figures. Turning on, expanding,
window changes and focus changes request an immediate read. During a drag,
defer selection reads and synchronous focus checks until mouse-up. Window IDs and a selection generation reject stale results.
Timeouts, an unavailable Finder and window-ID races are retried quietly on the
next poll while the current preview stays visible; after three consecutive
failures (0.75 seconds) the panel shows the problem and backs off for two
seconds. When a read returns the same selection, MacEase compares the selected
file's identifier, size, modification date, readability and download status
off the main thread, no sooner than a second after the last inspection, and
inspects it again if any changed, so a save at the same path or a read failure
that has since cleared updates while Finder is in front, and a file that keeps
changing reloads at most once a second. Denied Automation shows its notice at
once and stops polling until Try Again. Changing the file types or trusted
folders in Settings re-evaluates the current selection at once; appearance
settings apply without reloading.

The Accessibility prompt appears only when the user turns the preview on; it is
never shown at launch. Until Accessibility is granted, a centered titled,
resizable window (360 by 600 points, minimum 280 by 420) lists the two
permissions in order, 1 Accessibility and 2 Automation, each with its status and
a System Settings button, and checks Accessibility every second so that the
panel docks as soon as it is granted. Try Again remains for Automation denial,
timeouts and tracking failures. Other tracking, selection and file failures are
logged and shown explicitly. The host declares an English
NSAppleEventsUsageDescription. The Finder extension remains sandboxed and never
reads selected file contents.

**Layout.** Use the system window background for the pane. Limit regular
Liquid Glass to the collapsed tab and use an opaque background there under
Reduce Transparency. Draw a stronger outline under Increase Contrast.
Give reading areas their own backgrounds. The
undocked permission window stays opaque. A 36-point header separated by a
hairline starts with Collapse Preview and shows the selected file's name
(13-point semibold, middle-truncated, never narrower than 60 points, full
name as a tooltip and a VoiceOver heading), then Edit in MacEase
(`slider.horizontal.3`, only when Edit Photo or Edit Video applies to the file;
it opens the editor through the same route as the Finder menu) and Open (the
default app's icon, tooltip "Open with App", absent for folders), then the "n
of m" stepper (multiple selections only) and Close. These are plain
toolbar-style buttons in the non-activating panel, so clicking them never takes
keyboard focus from Finder; Open asks the system to open the file and logs a
failure. The name always belongs to the selected file; while the next file
loads and the previous one still shows dimmed below, Edit and Open stay
disabled, so they never act on a file other than the one shown. The stepper collapses from "12 of 48" to "12/48" to arrows only before
the name shrinks below its minimum; VoiceOver still reads "12 of 48". Below it,
one 52-point bar, aligned with Finder's toolbar, holds the viewer's controls
across its full width (ADR 0106). Viewer controls drop secondary text and
then collapse labels to icons before anything truncates. One-line notes, such as
a name mismatch or a restriction, sit under the bar with their full text as a
tooltip. Images, video, PDF and Quick Look fill the panel edge to edge. The
panel waits only for the file kind, not for metadata, decoding or folder walks.
While the next file is inspected, the previous preview stays visible but stops
taking clicks, control actions and Space at once, and its media loading,
playback or conversion stops; after 200 ms it dims to 40% with a small spinner
tied to the current selection, without a cross-fade. The header stays
available. When the previewed file changes, VoiceOver announces
"name, kind" using the file system's kind, queued after current speech. With a
multiple selection, Command-Option-Left and Command-Option-Right step through
it, and Space plays or pauses media and animations. These panel shortcuts give
way to the first responder: they do nothing while focus is in text, a field
editor, web content or any responder holding a copyable selection, including
Live Text, PDF and web selections, and under Full Keyboard Access Space stays
with the focused control. Tooltips name the shortcuts.

**Viewer selection.** A folder or package always uses QLPreviewView, even when
named like a file, and so do Finder aliases and symbolic links, including broken
ones, so their names never route link bytes to a specialized viewer. Regular
files resolve by UTType conformance and extension: PDF; HTML (`html`, `htm`,
`xhtml`); property lists; JSON; Markdown (`md`, `markdown`, `mdx`); SVG; fonts
(`ttf`, `otf`, `ttc`, `otc`, `woff`, `woff2`); images; audio; video, including
MKV, WebM, AVI, WMV, ASF, FLV, Ogg video, MPEG, VOB, M2TS, 3GP and RealMedia;
archives (`zip`, `tar`, `tgz`, `tbz`, `tbz2`, `txz`, `gz`, `bz2`, `xz`); and
text, covering source code, plain text, CSV and TSV, XML and a list of
configuration, script and source extensions. Files without a telling extension
open as text by exact name, case-insensitively: `Makefile`, `GNUmakefile`,
`CMakeLists.txt`, `Dockerfile`, `Containerfile`, `Gemfile`, `Rakefile`,
`Podfile`, `Brewfile`, `Fastfile`, `Vagrantfile`, `Jenkinsfile`, the shell
startup files `.bashrc`, `.zshrc`, `.bash_profile`, `.zprofile`, `.zshenv` and
`.profile`, and the dotfiles `.env`, `.editorconfig`, `.gitignore`,
`.gitattributes`, `.gitmodules`, `.gitconfig`, `.npmrc` and `.dockerfile`, plus
any name starting with `.env.` or `Dockerfile.`. `.ts` and `.mts` open as text
unless their content is an MPEG transport stream, which opens as video. `.7z`
and `.rar` keep Quick Look. A type switched off in Settings > Finder Windows
uses Quick Look, and unknown types keep Quick Look.

Before a specialized viewer opens, the first bytes are identified. An empty file
shows "This file is empty." A file named as text, HTML, Markdown, JSON, a
property list or SVG whose content is binary shows "This file doesn’t appear
to be text." and is never decoded. Other mismatches keep the viewer and show
"The file name doesn’t match its content (PNG)." with the detected
format's localized name. Identification reports PDF only with `%PDF-` at offset
zero, distinguishes Mach-O and universal binaries from Java class files, treats
C0 control bytes other than tab, line breaks, form feed and ESC as binary, and
shares the text test with the encoding detection below. A byte order mark
requires decodable text. Untagged MPEG audio requires headers for two consecutive frames. The
second header must match the MPEG version, layer and sample rate at the
calculated frame boundary. Layer III is displayed as MP3 and Layers I and II
as MPEG audio. Free-format streams (bitrate index 0) and untagged fragments
too short to contain the second frame's header are not identified as MP3.

**Trust.** A file is restricted when the symbolic link itself or its resolved
target carries `com.apple.quarantine`; an attribute that cannot be read counts
as quarantined. Restriction wins over Trusted Folders. A file is trusted when its
resolved path lies inside a folder listed in Settings > Finder Windows > Trusted
Folders; the stored paths are standardized and deduplicated. The HTML rules
below and ADR 0073 describe what each state permits. Restricted Markdown embeds
no images, and restricted media is not converted: "This file is from the
internet, so MacEase doesn’t convert it. Open it in a media player."

Specialized viewers:

- **Text and code** use a TextKit 2 NSTextView with logical line numbers, the
  code font and size from Settings (System Monospaced, 12 points, 9–24) and line
  wrapping from Settings (on). Text is selectable and read-only; editing was
  removed. Reads take at most 4 MiB; larger files display the first 256 KiB with
  a note. An excerpt may omit an incomplete final encoded character.
- **Highlighting** covers the first 512 KiB, cut back to a whole UTF-8 scalar,
  off the main actor and cancelled with the selection. A local declarative
  tokenizer has 47 grammars, chosen by exact file name first and then by
  extension (ADR 0084): Swift, C, C++, Objective-C, Objective-C++, Go, Rust,
  Java, Kotlin, C#, Scala, Dart, F#, Visual Basic, Solidity, JavaScript and
  TypeScript, Python, Ruby, PHP, Groovy and Gradle, Lua, Perl, R, Julia,
  Elixir, Clojure, shell, PowerShell, Windows Batch, SQL, JSON (with JSONC and
  JSON5), YAML, TOML, INI-style configuration (including `.properties`, `.env`
  and Git configuration files), Dockerfile, Makefile, CMake, Terraform/HCL,
  Protocol Buffers, GraphQL, CSS (with SCSS, Sass and Less), markup (HTML, XML,
  SVG, property lists, Vue, Svelte and Astro, with embedded `<script>` as
  JavaScript and `<style>` as CSS), Markdown and MDX, LaTeX, reStructuredText,
  AsciiDoc, and diff/patch. PHP starts in markup and switches to PHP between
  `<?php`, `<?=` or `<?` and `?>`. Plain text, logs, CSV, TSV, subtitles,
  `.sln` and Git ignore and attributes files stay uncoloured. Token kinds are
  keyword, type (types and built-ins), string, comment and number, plus added
  and removed diff lines. A word right after `.` is not a keyword unless the
  dot belongs to `...`. Delimiters that cannot be mistaken (block comments,
  triple quotes, Markdown and AsciiDoc fences, raw strings, Lua long brackets,
  heredocs and here-strings) run to their closer or the end of the scanned
  text; single-line strings stop at a line break; multi-line strings opened by
  one quote character stop after 256 lines or 16,384 UTF-16 units. Colours are
  adaptive sRGB values with Increase Contrast variants. In diff and patch
  files, added and removed lines keep their green or red text and get a tint
  across the full width of the view, including empty `+` and `-` lines and
  every wrapped line; the tint lies beneath glyphs and is cut out where the
  selection is drawn, and the empty line after a final line break is not
  tinted.
- **Hidden and direction-changing characters** are marked in the source view
  (ADR 0084). One scanner, `PreviewInvisibleScanner`, decides which characters
  are flagged:
  - Always: C0 controls other than tab, line feed and carriage return; DEL and
    C1 controls (U+007F–009F); U+034F; Hangul fillers (U+115F, U+1160, U+3164,
    U+FFA0); U+17B4–17B5; U+180E; U+2028 and U+2029; bidirectional embeddings
    and overrides (U+202A–202E) and isolates (U+2066–2069); U+2060–2064;
    U+2800; U+FFF9–FFFB; and tag characters (U+E0000–E007F) except inside a
    subdivision flag: U+1F3F4, two lowercase tag letters, one to four lowercase
    tag letters or digits, then U+E007F.
  - U+FEFF anywhere but the first character of the file.
  - Variation selectors U+FE00–FE0F without a base that can carry them: after
    an ASCII character only U+FE0E and U+FE0F after `0`–`9`, `#` or `*` are
    exempt; after other characters they are exempt unless the base is white
    space, default-ignorable or itself flagged. Ideographic variation selectors
    (U+E0100–E01EF) are flagged unless they follow an ideograph.
  - U+200B, except in prose kinds (plain text, Markdown, reStructuredText,
    AsciiDoc, LaTeX and markup) between two non-ASCII letters or marks, as in
    Thai, Khmer or Japanese word breaks.
  - U+200C and U+200D, except next to a virama, next to a right-to-left letter
    or between two emoji.
  - U+200E, U+200F and U+061C: in code and configuration kinds, unless the
    nearest letter on each side within the line is right-to-left; in prose
    kinds, when next to an ASCII letter or on a line without right-to-left
    script. Right-to-left script includes U+10800–10FFF and U+1E800–1EFFF.
  - U+00AD in prose kinds outside a word, and in code next to ASCII or outside
    a word.

  The scan covers the same 512 KiB as highlighting. Marks are drawn by a
  TextKit 2 layout fragment and never stored as text attributes, so
  characters, shaping, Copy, Find, selection, line numbers and wrapping are
  unchanged. Each flagged character gets a 2-point orange bar with a small
  triangle head at its caret position, full line height, above glyphs and the
  selection (adaptive sRGB: #BF5200 light, #FF9E33 dark, #993D00 and #FFBD61
  with Increase Contrast). A character at a line end or wrap break is drawn
  after the last glyph of its visual line. Pointing at a mark shows its code
  point and Unicode name, for example "U+202E RIGHT-TO-LEFT OVERRIDE", with
  `<control>` for unnamed controls and "×2" for stacked characters at one
  position. Bidirectional controls and tag characters are always drawn and
  get a tooltip; other flagged characters are capped at 100 per visible line
  fragment, and the last drawn one then adds "N more hidden characters on
  this line aren’t marked." In Source mode only, when the shown text contains
  a bidirectional control or a tag character outside a flag, an orange note
  says "This file contains N hidden or direction-changing characters.", where
  N counts every flagged character, and "at least N" when the file was cut to
  an excerpt or its text is longer than the 512 KiB scan. Other classes are
  marked without the note. VoiceOver reads the note; marks have no
  per-character accessibility. Files with nothing to mark and no diff lines
  use TextKit's plain layout.
- **CSV and TSV** offer Table and Source; Table is the default for every newly
  selected file. The table is built from the text the viewer decoded, so the
  encoding menu applies to both and a new encoding rebuilds it. Parsing
  follows RFC 4180 (quoted fields, doubled quotes, line breaks inside quotes,
  CRLF, LF or CR record ends, a last line without a break) and accepts ragged
  rows, showing missing cells empty; a quote opens a quoted field only at the
  start of a field, text after a closing quote is kept, an unterminated quote
  runs to the end, and no file is rejected. `.tsv` uses tab. `.csv` honours a
  first line `sep=,`, `sep=;` or `sep=` followed by a tab, which is not shown
  as a row; otherwise the first record is read with comma, semicolon and tab,
  and the separator yielding the most fields wins, ties preferring comma, then
  semicolon. The first row is the column header and stays visible. Columns
  are sized off the main actor from the header and the first 20 rows, measuring
  at most 80 scalars per cell, within 40–240 points, can be resized, and scroll
  horizontally. A column is numeric, right-aligned and sorted by value when
  every non-blank cell is a decimal number (optional sign, digits with at most
  one decimal point, optional exponent; hexadecimal, `nan` and `inf` are
  text). Clicking a header sorts numeric columns by value with empty cells
  first when ascending and other columns with Finder's localized comparison;
  equal values keep file order, and a third click restores file order. Cells
  show one line: line breaks, tabs and other C0 controls appear as Unicode
  control pictures, DEL as ␡, and every character the source view would mark
  as U+FFFD, except that a U+FEFF at the start of a cell is also replaced; a
  cell shows at most 1,000 scalars, cut at a grapheme boundary with an
  ellipsis, and its tooltip holds the cleaned text. Rows can be selected;
  Command-C copies the selected rows, without the header, as tab-separated
  text, quoting cells that contain a tab, a line break or a double quote.
  Table mode shows no hidden-character note. The table holds at most 50,000
  data rows and 256 columns; a note says "Showing the first 50,000 rows",
  "Showing the first 256 columns" or both. Files over 4 MiB open in Source,
  and Table then shows "Files larger than 4 MB can’t be shown as a table."
  with Show Source. A decode failure shows its message without Show Source.
  Parsing, measuring, sorting and Find run off the main actor, are cancelled
  when the selection or encoding changes, and never show a table built from an
  older rendering. Clicking the table makes the panel key; Full Keyboard
  Access reaches it by Tab, and VoiceOver gets a native table labelled
  "Table". Quarantined files are shown.
- **Encodings.** Automatic detection is strict: a candidate must decode with no
  disallowed control, private-use, unassigned, surrogate or replacement
  characters. Byte order marks win, then UTF-32 and UTF-16 by NUL position,
  surrogate pairs and byte-lane statistics, then UTF-8, Shift_JIS (CP932),
  EUC-JP, ISO-2022-JP, Windows-1252 and ISO-8859-1. GB18030 is detected only by
  its four-byte mark; GB18030, Big5 and EUC-KR without a mark are chosen manually
  because their byte ranges overlap the others. The encoding menu lists
  automatic detection, UTF-8, UTF-16, UTF-16 LE/BE, UTF-32, UTF-32 LE/BE,
  Shift_JIS, EUC-JP, ISO-2022-JP, GB18030, Big5, EUC-KR, Windows-1252 and
  ISO-8859-1, shows the detected or chosen encoding, and collapses to an icon
  when narrow. An explicit choice re-decodes the retained bytes without
  replacing invalid characters; a decode failure suggests another encoding only
  when the menu is visible.
- **HTML** offers Preview and Source. A file opens in Source unless it is in a
  Trusted Folder or its current version has interactive consent. Preview is
  static, view-only and offline (`staticPreview`): content JavaScript is off;
  content rules compiled before any load deny every scheme except `file:`,
  `data:` and `blob:` and block `^https?://` and `^wss?://`; the website data
  store uses a fail-closed SOCKS5 proxy (`127.0.0.1` on an unassigned port,
  failover off, no exclusions); a guard script in an isolated content world,
  installed at document start in every frame, cancels the default action of
  clicks, auxiliary clicks, Return key presses, `beforeinput`, form submission
  and drags of links, images and media, including events retargeted out of
  closed shadow roots, while text stays selectable, `<details>` still toggles
  and same-document fragment links scroll by id, `name` or GitHub-style heading
  slug; a neutralizer at document end removes `href`, `xlink:href`, `ping`,
  `download`, `action` and `formaction`, disables form controls and removes
  `contenteditable` across HTML, SVG, MathML, open shadow roots and inline-XSLT
  XHTML, keeps link colours, and puts each removed destination in a tooltip.
  The context menu keeps only Copy, Look Up and Speech, plus Share when the
  click was not on a link or image; drops are refused. One button, **Run
  Scripts with Network Access**, switches the current file version to
  `interactive`: scripts and network access together, without the guard
  scripts, for that resolved path and file stamp (identity, size, modification
  and status-change times) until the file changes or MacEase quits. There is
  no state with scripts but without network access. Files in Trusted Folders
  open directly in interactive Preview. Restricted files render a sealed page
  generated from the file's text, allowing only `data:` and `blob:`, with no
  folder access and no interactive button. Unrestricted files directly in the
  home folder, `/Users` or `/` render inline without folder access; other
  files load with `loadFileURL` and read access to their resolved parent folder
  only, so an interactive or trusted page can load files from its own folder,
  including quarantined ones. Every entry into Preview and every reload reads
  the file once through one descriptor, evaluates quarantine, trust and consent
  against those bytes, and checks the stamp and quarantine again immediately
  before loading; any change starts the evaluation again. Navigation permits
  only GET requests for the selected local main document without a query
  change; other files, hosts, schemes, subframes, forms, popups, downloads,
  file pickers and camera or microphone requests are denied. HTML loaded from
  its file may be up to 64 MiB; HTML rendered from text (restricted or in the
  home folder) is limited by the 4 MiB text read and shows "Files larger than
  4 MB can’t be previewed here." with Show Source. Notes under the bar state
  the active state in plain words.
- **Markdown** offers Preview and Source through the safe cmark conversion and
  its 1 MiB input limit, rendered as a sealed generated page with the static
  guard. External links show their destination as a tooltip and stay inert;
  fragment links scroll, so tables of contents work. Images in the Markdown
  file's own folder are embedded as data URLs, at most 8 MiB each and 32 MiB in
  total, through the folder descriptor opened when the file was read, so
  replacing the folder path afterwards cannot redirect them. Symbolic links,
  absolute paths, parent traversal, non-images and remote URLs are not
  embedded. Source remains available when rendering fails.
- **JSON and property lists** offer Formatted and Source using the engine
  formatters. Binary plists display formatted JSON only. Files over 4 MB show
  "Files larger than 4 MB can’t be formatted." with Show Source. Source bytes
  are never rewritten.
- **SVG** offers Preview and Source. Preview draws the file as an image element
  over a checkerboard in a sealed generated page, so scripts and external
  references in the SVG never run; Find is available in Source. A binary file
  named `.svg` is refused as above.
- **Fonts** load TTF, OTF, TTC/OTC, WOFF and WOFF2 files through Core Text and
  show the face name; below it the style name when Core Text has one, the glyph
  count ("Italic · 2,490 glyphs", "1 glyph") and, for collections, "Face 3 of
  4"; and the sample text from Settings at 12, 16, 20, 28, 40 and 64 points.
  Collections add a pop-up menu of every face name with Previous Face and
  Next Face buttons, and the sample switches to the chosen face; single-face fonts show
  no control. Every newly selected file starts at its first face. Files
  over 64 MiB, collections over 64 faces, and WOFF/WOFF2 files whose declared
  or decompressed sizes exceed those limits are refused with a message before
  Core Text sees them; decompression is streamed and bounded. Fonts Core Text
  cannot load use Quick Look.
- **Images** open at Fit. Fit and 100% are toggle buttons that show which one is
  active; any other zoom (pinch, smart zoom) shows a percentage beside them, and
  100% stays exact across displays with different backing scales. Fit can go
  below 1% so very wide images remain whole. Double-clicking or a two-finger
  double tap switches between Fit and 100% around the pointer; double-clicking
  recognized text selects it instead. Zoom changes animate for 0.15 seconds
  unless Reduce Motion is on. The first decode is capped at 4,096 pixels on the
  long edge; zooming past it loads the full image when its pixels need at most
  256 MiB, otherwise the bar shows Reduced and Info lists the reduced size.
  Images over 65,535 pixels on an edge or 500 megapixels are not decoded.
  Images with alpha draw a checkerboard of 8-point squares behind them whose
  shades follow light, dark and Increase Contrast. Images with HDR headroom
  render with constrained high dynamic range. Live Text analyses still images
  between 32 pixels on the short edge and 100 megapixels on device with
  VisionKit, text only, 350 ms after the first frame appears and off the main
  actor; a selection change cancels it. Recognized text can be selected,
  copied and looked up; clicks that start no selection leave Finder focused,
  and the system Live Text button is hidden. The Info popover lists dimensions,
  resolution, color profile, bit depth, HDR headroom, camera, lens and capture
  date when present, and "Location: Included in the file" when GPS data exists;
  coordinates are never shown. Animated GIF, APNG, WebP and HEICS images up to
  2,000 frames play the number of times the file declares (0 means forever),
  stop on the last frame, and restart with Play. Frame delays below 20 ms use
  100 ms and delays above 60 seconds are capped. Frames are cached when the
  whole animation fits in 64 MiB; otherwise each frame is decoded just in time
  with one frame of lookahead. Under Reduce Motion, animations start paused on
  the first frame.
- **Video** uses AVPlayerView's inline controls. **Audio** shows embedded
  artwork, decoded off the main actor at most 512 pixels (artwork over 16 MiB or
  32 megapixels is not used), or the file icon, then title and artist when tagged,
  a full-width scrubber with elapsed time and duration, a play button and a
  mute button (**Mute** / **Unmute**) with a volume slider; volume and mute last
  for the app session. Media that AVFoundation cannot play, such as MKV, WebM,
  Ogg, FLAC or multi-track Matroska, shows "This format can’t be played
  directly." with **Convert and Play**, which converts a temporary copy with
  progress and plays it: compact 192 kbps AAC (ALAC in CAF above six channels)
  for audio, at most 30 minutes of audio, 10 minutes of video and 512 MiB of
  input. Media the native engine cannot decode at all, such as WMV, ASF, MPEG
  program streams, VOB, RealMedia, WMA, WavPack, Monkey's Audio, DTS or AC-3,
  also shows the button; pressing it converts through the staged fallback of
  section 25.3 (ADR 0082). Selecting such a file runs nothing from the
  fallback, not even `ffprobe`: the viewer shows the button after the size
  limit and the quarantine rule. When the button is pressed, `ffprobe` reads
  the duration first, the 10- and 30-minute limits apply ("This file is too
  long to convert for preview. Open it in a media player."), and the
  conversion then has five minutes of wall-clock time. A file whose name
  matches but whose content cannot be read shows the button and fails after
  it is pressed. Playback uses the first video and first audio track; other
  tracks, subtitles and chapters are not played. Quarantined files are never
  converted. Changing the selection cancels the conversion and deletes the
  copy. These throwaway copies skip the stream-consent question of section
  8.2 because nothing is saved. Errors other than a decoding failure show
  their specific message instead of the button. Every preview asset forbids
  external references and shows the message of section 8.2.
- **PDF** uses PDFView with an editable page readout ("3 / 24"; Return jumps;
  invalid entries reset), a table-of-contents popover when the document has an
  outline (at most 2,000 entries), Fit Width and Actual Size, which show their
  state (a zoom menu when narrow), Find through PDFKit with all matches
  highlighted, and an inline password field for locked PDFs: "This PDF is
  locked with a password.", then "The password is incorrect." until new input
  is typed.
- **Archives** show a read-only contents list (ADR 0085). ZIP, TAR, TAR behind
  exactly one of gzip, bzip2 or xz (`tgz`, `tbz`, `tbz2`, `txz` and
  `.tar.gz`-style names), and single `gz`, `bz2` or `xz` files are listed in
  process with libarchive; 7z and RAR keep Quick Look. Nothing is extracted,
  staged or written. ZIP uses the seekable reader with the central-directory
  preflight of section 8.14 and must yield as many headers as the validated
  directory holds. Compressed input passes through two stages: one
  decompression layer reading 4 KiB of input at a time, then a filterless
  TAR or raw reader taking decoded blocks of at most 64 KiB; chained filters
  and filters that would need an external program are refused. Every block
  checks the deadline, cancellation and a 64 MiB decoded-byte budget, with no
  exemption for links, sparse files or PAX headers. Listing stops at 100,000
  entries, 32 MiB of names, 64 MiB of decoded bytes or 10 seconds and says
  which limit stopped it, for example "Showing the first N items." or
  "Listing timed out. Showing the first N items."; with no rows it says why,
  such as "This archive has too many items to list." A damaged archive shows
  the rows read before the damage with a note, or "This archive is damaged,
  so its contents can’t be listed." "This archive is empty." is reserved for
  containers with no entries. An all-zero `.tar` of 1,024 bytes to 1 MiB in
  512-byte blocks is listed as an empty TAR. Encrypted ZIP entries show a lock
  and a note. Quarantined archives are listed. Entry names follow the rule of
  section 8.5: UTF-8 first; with Japanese among the preferred languages,
  strict CP932 for the whole archive; otherwise ZIP names are read as CP437
  and a TAR with names that are not UTF-8 shows "This archive uses a text
  encoding for file names that MacEase can’t read." The preference is read
  once by the app and passed to the listing. Display names are inert:
  controls, line and paragraph separators and bidirectional formatting
  characters show as U+FFFD, names longer than 1,024 scalars are shortened in
  the middle, empty and `.` components are dropped, and `..` and absolute
  paths appear literally as folders. Nesting deeper than 256 levels keeps the
  file under its 256th-level folder with the rest of the path in its name.
  The list is an outline with Name, Size, Date Modified and Kind; Kind hides
  below 600 points and Date Modified below 460. Folders sort first when
  Finder's Keep Folders on Top is set. Sorting and filtering run off the main
  actor; Size and Date Modified keep folders and unknown values last and break
  ties by name. A summary such as "128 items, 45.2 MB uncompressed" sits under
  the bar, counting implied folders as items. The bar holds a Search field for
  names and paths and, for ZIPs, a Browse Contents button that opens the
  section 8.14 window. Rows cannot be opened, dragged or previewed; Copy Path
  (Command-C or the row's context menu) copies the decoded entry path as
  stored, without the display substitutions. VoiceOver reads name, kind, size, date and Encrypted for each row, the
  path as help, and announces the summary when listing finishes. Settings >
  Finder Windows has an Archives type, on by default, including for settings
  saved before it existed.

**Find.** One Find bar serves text and source views, CSV and TSV tables,
rendered Markdown and HTML, and PDF. The magnifying-glass button or Command-F
opens it while the panel is key; Return and Shift-Return or Command-G and
Shift-Command-G move between matches; text, tables and PDF show "3 of 12",
while web pages report only "Not found" because WebKit gives no count. In a
table, Find counts matching cells case- and diacritic-insensitively, skips
the header, selects and scrolls to the match and marks its cell with the
system find highlight; sorting recounts in the new order and keeps the current
match. Escape or Done closes the bar and returns focus to the content. The
query persists while the same file stays selected.

File reads, text conversion, image decoding, font validation, PDF opening and
media conversion run outside the main actor; WebKit and AVFoundation use
asynchronous loading. Viewer identity follows the coordinator's selection
generation. Selection changes and a hidden panel cancel tasks, discard stale
results, release viewer content, pause playback and remove time observers.

Full screen, Spaces, Finder tabs, live AX-driven docking, native Quick Look
controls and Increase Contrast rendering require real-host validation with a
trusted build. The CSV and TSV table, font face switching, hidden-character
marks and the archive list were rendered offscreen only; their behaviour in a
real Finder window still needs checking. VoiceOver speech checks are outside
scope (section 21.3).

### 25.2 Finder storage bar

A display-only strip covers the bottom edge of the front Finder window while
Finder shows its status bar (ADRs 0076 and 0122). MacEase reads Finder's `ShowStatusBar`
preference from `com.apple.finder` with CFPreferences when the strip starts,
when MacEase becomes active and every five seconds. It never writes Finder
preferences and never relaunches Finder. Without the status bar the strip is
absent and Settings explains View > Show Status Bar.

The strip is a borderless, nonactivating panel at normal level, ordered
directly above the matched Finder window. It cannot become key or main, ignores
mouse events so clicks reach Finder's own bar, is excluded from the window cycle
and Mission Control (`transient`), and has no shadow or hover state. It can
join Finder across applications and in full-screen Spaces. It uses
Finder Preview's CGWindowID and motion display link, including when the preview
is off. It shares the selection poll and follows the same show and hide
rules, cancelling pending volume work while hidden. Its frame follows the
window’s bottom edge, using the
assumed metrics `statusBarHeight` 20 points, `bottomInset` 0, `iconSliderWidth`
133 points and `iconSliderMargin` 16 points from Finder's StatusBar.nib, which
still need calibration against a live Finder window. Its outer bottom corners use
Finder's 16-point continuous radius. In icon view, and whenever the view mode is
unknown, the strip leaves the trailing 149 points uncovered with a square
trailing corner so that Finder's icon-size slider stays visible and usable;
list, column and gallery views extend to the trailing edge. Only an expanded
overlay trims the strip to the uncovered side with a square cut corner.
An exterior pane or collapsed tab leaves the strip whole. Hide the strip
when it would be narrower than 160 points.

From left to right the strip shows the volume name (middle-truncated at
180 points), a 72 × 6-point capsule with the system accent colour over a
quaternary track, available and total capacity, and a right-aligned selection
count and combined file size. An empty selection leaves the right side blank.
The strip uses an opaque window background, a top hairline and 11-point text
with monospaced digits. As space runs out, hide the volume name, capacity
text, then the count if a size is available. Keep the gauge when even the
compact selection cannot fit. Increase Contrast adds a border to the track.
The fill animates for 0.18 seconds with ease-out unless Reduce Motion is on.
The native Storage accessibility value includes the full localized details.

Read logical sizes from Finder and accept them only for the current request,
front window, folder and ordered Finder references. Prefer bulk URL reads
when Finder supplies a complete list. Otherwise read the items individually.
End the current read on a timeout so the latest selection can proceed.
Discard cached sizes when Finder references change even at the same URLs.
Refresh when the selection changes and about every five seconds otherwise.
Show a total only for a complete set of nonnegative, whole byte counts that
fits in Int64. Folders, packages, unavailable URLs or sizes, and interrupted
reads leave just the count. Clear selection details on a window switch or
loss of Automation permission. The strip never opens, stats or enumerates
selected items. With Finder Preview off, selection results update only the
strip. Format sizes using the current locale's decimal file units.

For the startup disk, available space is
`volumeAvailableCapacityForImportantUsage` when positive, which includes
purgeable space as Finder does, otherwise `volumeAvailableCapacity`, clamped to
the total. For every other volume, MacEase never asks for resource values or
display names of a path inside it: capacity comes from the kernel mount table
(`getfsstat` with `MNT_NOWAIT`) and the name from the mount point's last path
component, which avoids file-access prompts and hangs on unresponsive mounts.
A volume without a positive total shows "Capacity unavailable" and no capsule.
The volume is matched lexically from the front window's folder, then from the
first selected item, then from the window's last known folder; without any, or
when the location's volume is gone (such as an ejected `/Volumes/<name>`), the
strip shows the startup disk labelled "(Startup Disk)". Volume reads run one at
a time off the main actor, are bound to the location they were requested for,
and refresh every five seconds while the strip is active.

The strip needs Accessibility and never prompts for it; without it the strip is
absent and Settings shows the status. Without Automation it shows capacity
without selection details. With no known folder it labels the startup disk.
Strip-only polling never requests consent, stops retrying after a denial,
logs the denial once, and
never puts Finder Preview into its Automation notice or blocks a consent request
made when the user turns the preview on. **Show storage bar in Finder windows**
in Settings > Finder Windows defaults to on independently of Finder Preview.
Respect a saved off preference. Turning it on reads the selection at once,
and turning it off removes the strip.
Finder's status bar metrics, colour match, Spaces, full screen, Mission
Control and tabs still need checking on a real Mac.

### 25.3 Media decode fallback

The native engine always reads a video or audio input first. When it cannot
open or decode the file (`decodeFailed` or `unsupportedCodec`), the operation
decodes the file with the bundled LGPL `ffmpeg` and `ffprobe` (section 22.2)
into a temporary intermediate in staging and runs unchanged on that
intermediate (ADR 0082). FFmpeg never writes a user's output and is not used
for Extract Original Audio. Container decodability is checked by scanning at
most 256 packets; frame-rate measurement scans at most 30,000 packets and
fails instead of assuming a rate. Undecodable audio in MOV or MP4 is checked
through `ExtAudioFile` first, so it raises a typed error rather than an
Objective-C exception. The fallback serves Finder operations that read media:
convert, compress by quality, preset or target size, resolution, speed, frame
rate, rotate, trim, remove audio, extract audio, thumbnails, animations,
subtitles, background removal, audio conversion, compression, normalization,
trim and Enhance Audio, plus Finder Preview's Convert and
Play. The photo and video editor opens only what the native engine reads.

`FileKind` classifies `wmv`, `asf`, `mpg`, `mpeg`, `m2ts`, `mts`, `vob`, `rm`,
`rmvb`, `3gp`, `3g2`, `mxf`, `dv` and `ogv` as video and `wma`, `ac3`, `dts`,
`mp2`, `wv`, `ape`, `tta`, `amr`, `ra` and `mka` as audio; `.ts` stays
TypeScript in the menu. Finder Preview offers Convert and Play through the same
fallback (section 25.1). Content identification accepts their signatures; an
MPEG transport stream needs three consecutive sync packets of 188 or 192 bytes,
four when the header covers four.

**A fallback-backed input never replaces its original.** Whatever the
operation or save mode, the result is committed as a new file beside the
original under the operation's ordinary new-file name (`_compressed`,
`_trimmed` and so on), Undo removes only that file, and in Replace mode the
item carries "Saved as a new file: MacEase cannot write the original format."
Replace-only loss refusals therefore become the warnings of a new file. The
decision is made in one place, when the engine settles the item's result.

**Every intermediate is verified.** After staging, `ffprobe` reads the
intermediate and one fixed list of twelve facts is compared with the
original's probe: mapped streams; each stream's start relative to the
earliest; video display dimensions, accounting for rotation, which is baked
into the intermediate's pixels; pixel bit depth and chroma subsampling, each
at least the original's; alpha presence; video frame count within one frame,
or duration within the larger of one frame and 0.05 seconds; audio channel
count; channel layout; sample rate within 1 Hz; audio precision class (lossy,
16-, 24- or 32-bit integer, 32- or 64-bit float); and audio duration within
0.1 seconds, accepting both Matroska `DURATION` conventions. Any unexplained
difference fails the item before the operation runs with "Couldn’t process
“name”: the file couldn’t be converted faithfully. Nothing was changed."

**Intermediates.** Video is written to MOV: 8-bit 4:2:0 SDR as HEVC
(`hevc_videotoolbox`, quality 90, keyframe every 30 frames, no B-frames); 10-bit
or PQ/HLG 4:2:0 as HEVC Main 10; 4:2:2 as ProRes 422; 4:4:4, RGB or odd
dimensions as ProRes 4444; alpha as ProRes 4444 with alpha, decoding VP9 alpha
with libvpx. VideoToolbox can encode ProRes in software when no hardware
encoder is available. Other alpha the decoder cannot read fails as unfaithful. Video
soundtracks become uncompressed PCM at 16, 24 or 32 bits or 32- or 64-bit
float. Audio-only input becomes ALAC in M4A when the layout round-trips exactly
(mono, stereo, 3.0, 4.0, 5.0, 5.1 or unlabeled up to two channels) at no more
than 24 bits, and PCM in CAF otherwise. Do not extract cover art for a fallback
conversion or transfer descriptive tags to the result. Protect extra pictures,
unidentified attachments and timecodes, including those stored as tags.

When extracting audio in a chosen format, the fallback stages only the
first soundtrack as PCM in MOV if both selected tracks start at zero and
the audio duration is known. Use that track’s duration to estimate space
and report staging progress. Verify the single track, its zero start,
duration, channel count and layout, sample rate and precision. Keep the
full video intermediate for other timings. Report omitted streams using
the original selection. Extract Original Audio still requires a direct copy.

**Playback and stream losses.** Read playback properties from the original
when the intermediate cannot carry them. Report Dolby Vision loss, changes
to field order and unsupported track settings under section 8.2.
A fallback video with variable frame timing (a frame
interval deviating more than 15%, ignoring differences under 2.5 ms) that is
re-encoded without a requested frame-rate change warns "Variable frame timing
converted to a constant frame rate; original kept." Streams the intermediate
cannot carry follow section 8.2: transforms ask, or omit them for new files
under Save without it, before staging; explicit exports take the first video
and audio stream, as the native path does, and report the other streams they
leave out.

**Hardening.** Every `ffprobe` and `ffmpeg` call uses `-protocol_whitelist
file`, an explicit single-family `-format_whitelist` (QuickTime demuxers with
`-enable_drefs 0 -use_absolute_path 0`, or the non-QuickTime list), `file:`
URIs, `-nostdin -hide_banner -n -threads 4`, a clean environment with `HOME`
and `TMPDIR` in staging and `PATH=/usr/bin:/bin`, and no certificate bundle.
External references are rejected on the original before probing and on every
staged output. A probe has a 30-second wall-clock limit; a transcode fails
after 60 seconds without its reported output time advancing. Before staging,
the estimated intermediate plus a margin of up to 512 MB must fit on the
staging volume, and free space and the staged size are rechecked every second;
a shortfall fails with "Couldn’t process “name”: not enough disk space (needs
about …, … available). Free up space and retry." The same message serves
reverse rendering. Child-process failures are typed (timed out, output limit,
disk full, permission denied, signalled, exited), and disk-full or
permission errors are recognised only from the line-final error text, so file
names cannot imitate them. The native error is restored only when FFmpeg also
rejects the media. A missing converter fails with "Couldn’t read “name”: the
media converter component is missing. Reinstall MacEase and retry." Activity
shows **Converting input** with progress before the operation's own phases.
Staging is removed on completion, cancellation and the next launch.

### 25.4 Folder backgrounds

**Settings > Finder Windows > Folder Backgrounds** shows one chosen image behind
the files of each folder the user adds. Nothing runs at launch, watches Finder
or overlays its windows, and no folder changes until the user adds it.

MacEase sets `background picture`, from Finder's published scripting
dictionary, on the folder's icon view options. Measured on macOS 27.2.1, Finder:

- shows the picture in Icon view only, and has no such property for List,
  Column and Gallery views, the sidebar or the toolbar. The sidebar of the
  active window takes on the picture's colors through Liquid Glass;
- draws the picture at its point size from the top left, never scales it and
  leaves the area beyond it plain;
- shows a change when the folder is next opened, and discards one made while the
  folder is open in a window or tab;
- returns no value for an existing picture, and offers no scripted way back to
  the Default background.

Changing every folder at once would mean changing Finder's own default view
options. MacEase does not, and that route is untested.

Center-crop the image to the largest screen or, when chosen, to the front Finder
window's size, keeping its proportions and honoring EXIF orientation. Measure the
window when that option or an image is chosen, and use the same size for folders
added later, whose windows must be closed. Without a measured window, use the
screen. Later window resizing does not update it. Write a JPEG at the display's resolution with a matching DPI.
Composite transparency onto white, because Finder keeps file names black over a
picture. Frosted glass effect blurs and lightens the copy.

Each folder has its own generated file in `Finder Backgrounds` in MacEase's
support folder, beside a copy of the original image. The chosen image itself is
only read. Changing the image or an option replaces these files without changing
Finder's settings. Every update and removal is recorded in the settings and backs
up the previous files first. A failure restores them, and an interrupted change
settles on the last saved settings when the store next loads. Backups are marked
as used before they are deleted, so an interrupted cleanup never removes a
restored file.

Before adding a folder, read its record in the parent folder's `.DS_Store`
without writing to it. Leave the folder unchanged when:

- it has a color or picture, unless the record names a file MacEase saved
  for that folder;
- the record cannot be read or parsed;
- Finder's default icon view has a custom background;
- it is open in a Finder window or tab, or an open window cannot be checked;
- it is a package, a volume's top level or the desktop, or its parent is not
  writable.

Finder can write a new setting to `.DS_Store` several seconds late (5.2 seconds
in one measurement). When any folder passes this check, wait 10 seconds once for
the whole selection. Check open windows before the wait and every second during
it, and refuse any folder that is open at one of those moments. Then repeat the
full check for each folder immediately before changing it. Show Checking…
meanwhile. A background that Finder saves even later
can still be missed. Adding several folders continues past refused ones and lists
each reason.

Remove deletes only that folder's generated file, which returns Finder to its
default look. Finder keeps an unused reference until the user chooses Default in
its View Options. MacEase remembers every file name it issued to recognize the
folder later, and never reuses one. Remove Image and Backgrounds also deletes the
image copy. Updates and removal touch only regular files listed in the saved
settings, directly inside the managed folder. If those settings are unreadable,
every change is blocked until Start Over, which forgets them and deletes no
files. Dark Mode still needs checking on a real Mac.

## Changelog

- 2027-01-01: Add optional folder backgrounds for Finder's Icon view, with a
  centered crop, a frosted effect and removal that leaves other files alone
  (section 25.4).
- 2027-01-01: Add Simplified Chinese and Korean to the app, Finder extension, preset names and settings search. Replace the Japanese redaction term 墨消し with 一部を隠す, 隠す部分 and 隠し方 (ADR 0129, revising ADR 0106).

- 2027-01-01: Expand Office exports for presentations, documents and
  workbooks. Protect hidden content during conversion (ADR 0128).
- 2027-01-01: Reuse compression preview settings, avoid repeated Ogg
  scans, allow dismissal of failed links, bound FLV preview and
  download work, reconcile Finder selections and validate edited presets
  consistently (ADR 0127).
- 2026-12-31: Separate Finder size reads and download processing, support
  retrying failed links, preserve compatible soundtracks during compression
  and bound repeated encoding and preview work (ADR 0126).

- 2026-12-31: Align MP3 rates, raise audio defaults, reuse download probes
  and skip redundant compression work (ADR 0125).
- 2026-12-31: Restore Finder companions on return, align the preview with
  Finder and keep analyzed downloads across URL edits (ADR 0124).
- 2026-12-31: Show the combined size of selected files in the default Finder
  storage bar (ADR 0122). Separate daily checks from real-time download
  tests and share project preparation across device checks (ADR 0123).
- 2026-12-31: Add Quick Search, repeat, saved workflows, trial compression
  comparisons, settings search and portable preferences (ADR 0121).
- 2026-12-31: Add optional Finder menu gestures and bring requested windows
  above Finder while app activation is pending (ADR 0120).

- 2026-12-29: Select video sections before downloading and save one locally
  trimmed MP4 (ADR 0119).

- 2026-12-27: Omit embedded descriptions in local media transforms without
  blocking replacement (ADR 0118). Avoid simulated saves and redundant
  standalone subtitle probes during downloads (ADR 0117).
- 2026-12-27: Clarify staged audio flag changes, show the subtitle count
  before renaming downloads and report pending history recovery (ADR 0117).
- 2026-12-26: Bring companion windows to Finder’s Space, add local diagnostics
  and a reviewed GitHub draft, and rename completed downloads with subtitles.
  Reduce installed size and repeated scanning, reads and probes (ADR 0117).

- 2026-12-26: Synchronize download retries and decisions across windows,
  clear superseded editor failures and retain only pending questions when
  closing a mixed Activity result (ADR 0117).
- 2026-12-26: Preserve Finder focus for background requests and show Activity
  automatically only for failures and questions (ADR 0117).
- 2026-12-26: Dock a collapsible Liquid Glass preview outside Finder and keep
  the storage bar clear of an expanded overlay (ADR 0117).
- 2026-12-26: Accept multiple links and editable download names, unify track
  selection across resolutions, align default audio with Audio Only, inspect
  both inputs before merging and preserve HDR and variable frame timing in
  MP4 conversion (ADR 0117).
- 2026-12-26: Preview and apply sorted numeric and alphabetic names from a
  folder or its background. Keep failed Undo retryable, report completed
  restores when history cannot be saved, and isolate pending rename recovery
  from read-only work, history compaction and Quit (ADR 0117).
- 2026-12-26: Reserve HatchZip session IDs before execution to keep active
  extractions out of Resume (ADR 0117).
- 2026-12-14: Preserve one packet of AAC-LC priming and the audible range
  when copying a full Matroska track to MP4, MOV or M4V (ADR 0116).
- 2026-12-14: Signal AAC encoder priming on every MP4, MOV and M4V encode
  to keep audio in sync across players (ADR 0115).
- 2026-12-14: Read both ISO and Adobe RGB gain-map calibrations on macOS 26
  and use an SDR output profile for masked gain-map photos (ADR 0114).
- 2026-12-14: Keep native SDR color tags during reversal, leave highlight
  headroom on video conversion to SDR and allow software ProRes (ADR 0113).

- 2026-12-14: Queue URL analysis independently of downloads, remember download
  choices, resolve nested playlists, prefer Finder’s reserved preview area and
  stage signed release candidates for acceptance (ADR 0112).

- 2026-12-12: Unify Copy Path into one shell-quoted Finder command, remove Create Icon (`image.iconSet`) while keeping Convert > ICO/ICNS and historical record decoding, optimize Apple Silicon SIMD/vDSP/POSIX hot paths with property-based invariant tests, and link bundled Python against shared OpenSSL 3.5.10 while pruning unused C extensions and stdlib packages in `media-tools` (ADR 0111).

- 2026-12-12: Check Finder isolation, native and Swift notices, locked package tests and device test reports. Run app-hosted tests in CI (ADR 0110).

- 2026-12-07: DOCX to PDF applies picture crops, turns and flips, sizes each picture in a Word group, and never fails a conversion because of its pictures: on any picture error the plain import is written and the package's media are counted as not kept. Kept pictures share one memory budget and one decoded copy per target and size, and stop once the 256-page limit is certain. DOCX files may be 64 MiB with 96 MiB of media, read one at a time; other document types keep 8 MiB and 32 MiB (ADR 0109).

- 2026-12-07: DOCX to PDF keeps embedded pictures, which AppKit's importer dropped. Pictures are read from the package, placed inline in reading order at their Word size and downsampled; pictures that cannot be shown are counted in a warning. ODT and RTF pictures remain a known limit (ADR 0109).
- 2026-12-07: Positive Tint renders more magenta and negative Tint greener, matching the green-to-magenta Tint in Photos; both were reversed before. Photos, video previews and video exports that use Tint now render with the opposite colour cast to earlier versions; no style uses Tint and no stored value needs migrating (ADR 0108).
- 2026-12-08: Record two history limits: a crash between a published Replace and its record loses the Undo entry but no data, and two instances sharing a support folder can truncate history appends. Write-ahead recovery was tried twice and rejected in review.
- 2026-12-07: Fuse download source verification with conversion, preserve conventional original audio extensions, accept full zero-start episodes and retain downloads for grouped omission decisions.

- 2026-12-07: Exclude system sleep and local packet scans from download inactivity budgets. Count staged rewrites and transfer messages (ADR 0105).

- 2026-12-07: Keep full download verification outside the shared save gate and refuse changed staged files at publication.

- 2026-12-07: Compact download analysis metadata and count nested entries against one per-root budget.

- 2026-12-07: MP4 and WebM downloads disclose stream mapping and request consent for actual omissions (ADR 0075).

- 2026-12-07: Time-range clips report the native transfer limitation during analysis.

- 2026-12-07: Classify download restrictions and localize terminal failures in the panel and Activity.

- 2026-12-07: Bound download stalls by stage and release the lane on timeout.

- 2026-12-07: Audio conversion maps the track used for codec planning.

- 2026-12-07: Original Audio copies the selected stream, including PCM and AC-3.

- 2026-12-07: Images rejects channel and portfolio indexes before any page request. The registry digest also pins admission decisions.

- 2026-12-07: Download conversions enforce strict source and output verification.

- 2026-12-07: Positive Warmth and the Warm style render warmer and the Cool style cooler; all three were reversed before. Photos, video previews, video exports and style tiles that use Warmth, Warm or Cool now render with the opposite colour cast to earlier versions; no stored preset or Copy Edits value needs migrating (ADR 0106).
- 2026-12-07: Japanese uses macOS's terms: オーディオ for audio, 墨消し for redaction and カラー for colour controls, across the app and README.ja.md, guarded by a test of forbidden variants (ADR 0106).
- 2026-12-07: Save panels for exports that keep existing files refuse a taken name with Foundation's message instead of asking to replace it; numbering stays for names taken after the panel closes (ADR 0106).
- 2026-12-07: The Markup palette's colour control is the standard colour well with the last eight colours of the session and an eyedropper; Pick Color from Screen and Copy as confirm with a banner naming the format (ADR 0106).
- 2026-12-07: Finder Preview gets a header with the file's middle-truncated name, Edit in MacEase for photos and videos and Open with the default app, beside the stepper and close button; in overlap mode it can collapse to a tab on Finder's edge for the session (ADR 0106).
- 2026-12-07: Styles show a grid of live thumbnails of the current photo, or the selected segment's first frame, with its redactions and in each style, rendered off the main actor and cached per photo or segment; tiles of another picture are cleared at once (ADR 0106).
- 2026-12-07: Markup items can be multi-selected (Shift- or Command-click, Select All) and cut, copied, pasted between editors through a private pasteboard type, duplicated (Command-D, Option-drag) and arranged (Keynote's Arrange keys), redactions only under the Select or Redact tool; Shift squares new redactions, keeps proportions while resizing and snaps endpoints to 45°, each as one Undo step within the existing limits (ADR 0106).
- 2026-12-07: The app test host never becomes a regular app, never activates and keeps its windows behind the desktop, so running tests no longer adds Dock icons or takes focus (ADR 0106).
- 2026-12-07: Editor windows close through one check (idle, asking or saving; pending async edits wait up to two seconds): a close during a save is refused, never queued, and the sheet's Save closes only on success. Quit is answered at once and shows one AppKit-worded alert (Review Changes…, Cancel, Discard Changes, without Discard while a save runs); joined videos and prefilled ranges need saving until written; a running save can be cancelled from its progress (ADR 0104).
- 2026-12-07: MacEase stays a regular app until the last editor window has finished closing and checks each activation-policy switch (ADR 0104).
- 2026-12-07: The editor's close sheet's Save is the toolbar Save; unsaved edits compare what saving would write; rotation swaps flip axes and flips mirror the crop and straightening; Compare ends on focus loss and Escape keeps Redo; Edit and Image list video Split, Freeze Frame, Save Frame and Markup Tools; the close sheet uses AppKit's document wording; save progress and problems use the status area (ADR 0104).

- 2026-12-07: Markup arrow nudges move one image point (ten with Shift) and a held key is one Undo step; palette tools get hover and press feedback and a chevron on the selected tool with options; crop handles use resize pointers and show thirds only while dragging; the drawing limit and new-file notices move to the status area under the viewer as information (ADR 0104).
- 2026-12-07: Editors bring MacEase's menu bar with Edit, View and Image commands that follow Photos for Mac (hold M, A/S/C, Z, Command-R and Option-Command-R, Command-E, arrows between photos), and Rotate Left joins Rotate Right (ADR 0104).
- 2026-12-07: The editor inspector is the system inspector column with a toolbar toggle and Option-Command-I, remembered per window; photo Markup hides it with an animated canvas, and Compare with Original uses a half-filled circle (ADR 0104).
- 2026-12-07: The editor shows the edited dot, asks Save, Don't Save or Cancel before closing or quitting with unsaved edits, and Escape cancels only the innermost tool state, never closing the window (ADR 0104).
- 2026-12-07: Correct the photo export repeatability claim after measuring cold and warm Metal shader caches. Masked source pixels retain their exact privacy guarantee (ADR 0107).
- 2026-12-07: A masked save checks that its staging directory is owner-only, with no group, other or ACL access, before writing into it, and fails the item otherwise; on volumes that do not record permissions this isolation depends on how the volume is mounted (ADR 0103).
- 2026-12-07: Masked edited content takes only the original's permission bits, never setuid, setgid or sticky; Undo restores those as far as the system allows (ADR 0103).
- 2026-12-07: The Trash copy made by a same-name Replace takes the original's group, mode and whole ACL, inherited entries included, before the original is touched, so Undo restores its access (ADR 0103).
- 2026-12-07: A masked Replace keeps the original's group, permission bits and ACL, set on the staged file before the swap; the Trash copy keeps the ACL for Undo (ADR 0103).
- 2026-12-07: Masked photos embed a system colour profile instead of one the system did not make, converting their pixels; masked videos drop extended language tags and inherit each listed field once across scopes and aliases; make, model and lens names must look like names and share 256 bytes, bounding inherited text at 873 bytes for photos and 338 for videos (ADR 0103).
- 2026-12-07: Masked output inherits a closed list of named, validated and re-serialised metadata fields; captions, titles, every other free-text, unknown or binary field and Finder tags are dropped, superseding the earlier choice to keep captions and titles. The byte-identity statement holds for exports rendered one at a time (ADR 0103).

- 2026-12-07: An edit with a redaction saves masked output: allow-listed metadata only, no XMP thumbnails, maker notes, gain maps, cover art, binary video items, Live Photo pairing or Finder comment, and Replace without the original's extended attributes. HDR photos are tone-mapped by their masked pixels, and the byte-identity statement now names auto-enhance, local adjustments, HDR and lossy encoders (ADR 0103).

- 2026-12-07: One stage builds the masked source at source resolution, solid regions first; every saved photo and video, analysis and preview reads only it, and photo exports keep other source bytes exact (ADR 0101).

- 2026-12-07: Redactions are rendered to pixels before any resampling, so hidden pixels no longer reach edges after rotation (ADR 0101).

- 2026-12-07: Mosaic blocks are exact means of the pixels they cover.

- 2026-12-07: Require consistent frame headers to identify untagged MP3 (ADR 0102).

- 2026-12-07: Failure reasons come from the tool's last `ERROR:` line, so
  advice yt-dlp prints after a region restriction no longer hides it.
- 2026-12-07: A failed analysis run is kept only as a playlist whose entry
  slots match its declared count; anything else fails with the tool's reason.
- 2026-12-07: Without a requested resolution, a video format with only
  fetchable audio downloads that audio instead of selecting nothing.
- 2026-12-07: SAMPLE-AES and other HLS only FFmpeg could read are refused at
  analysis when the manifest shows it, and FFmpeg never receives a transfer.
- 2026-12-07: Analysis reads a page's DRM mark from before format selection, so
  a protected page with clear formats is refused at analysis, as at transfer.
- 2026-12-07: Gallery routes come from the extractor class, so direct image
  links pass; every registry example is classified by the route test.
- 2026-12-07: MKV converts each MP4 timed-text track to SRT individually and
  refuses, before converting, media with a subtitle track Matroska cannot hold.

- 2026-12-07: Images admits only a reviewed allow table of gallery-dl routes,
  named from the pinned registry; profile media tabs are refused, Mastodon
  posts and gallery folders pass (ADR 0100).
- 2026-12-07: Distinct download failure reasons for region restriction,
  streaming-only formats, and gallery error records (ADR 0100).
- 2026-12-07: Downloads connect directly and ignore system proxies; stated as a
  known limitation.
- 2026-12-07: Recorded source links drop query and fragment unless a
  site-specific extractor recognised the page.
- 2026-12-07: Analysis keeps a complete playlist printed by a failed run and
  uses yt-dlp's own entry positions for shared pages.
- 2026-12-07: AES-128 HLS downloads natively; sources offered only over
  protocols that need FFmpeg or an external program are refused at analysis
  (ADR 0097).
- 2026-12-07: One DRM rule for analysis and transfer: a page marked possibly
  protected downloads from its clear renditions.
- 2026-12-07: Best video sorts by height ahead of site preference hints.
- 2026-12-07: Thumbnails are fetched under the same connect-time address guard
  as the download helpers (ADR 0096).
- 2026-12-07: Both address guards follow the IANA special-purpose registries
  from one table (ADR 0096).

- 2026-12-07: URL intake lowercases scheme and host, keeps path, query and
  fragment bytes, and rejects malformed percent escapes.
- 2026-12-07: Provenance records a direct media or image link without its
  query or fragment, which often carry expiring signatures; pages keep theirs.
- 2026-12-07: Download failure rows state the download reason in English and
  Japanese, classified from the terminal diagnostic line rather than any warning.
- 2026-12-07: MKV without re-encoding keeps every video, audio and subtitle
  track; MP4 timed text becomes SRT because Matroska cannot carry it.
- 2026-12-07: Offer a subtitle language only when it has a WebVTT or SRT
  track, so every offered choice can produce its sidecar.
- 2026-12-07: Probe playlists for a 513th entry so an unreported total cannot
  truncate silently; more than 512 selected items disable Download with a reason.
- 2026-12-07: A live, upcoming, protected or incomplete playlist entry is
  skipped instead of hiding its eligible siblings.
- 2026-12-07: Standalone and shared-page selections resolve again from the
  URL the user submitted, kept for the session, instead of the canonical page.
- 2026-12-07: A transfer receipt must report its own page and ID before
  commit (ADR 0092); a missing or null page no longer inherits the request's.
- 2026-12-07: Analysis keeps clear renditions when others are marked
  possibly DRM-protected; transfers never choose the uncertain ones.
- 2026-12-07: Images refuses profile, search, feed and album-index routes
  before fetching any page, using the pinned extractor's route name.
- 2026-12-07: Downloaded media opens only as self-contained local files in
  every FFmpeg and FFprobe run, including yt-dlp's own (ADR 0097).
- 2026-12-07: Download helpers and thumbnails connect only to public
  addresses, checked per connection, and ignore system proxies (ADR 0096).
- 2026-12-07: Best video compares muxed and video-only renditions, so a
  1080p muxed file wins over 360p video plus separate audio.
- 2026-12-07: yt-dlp never fakes a geographic origin header.
- 2026-12-07: Finder Preview keeps its separator and resize grip on Finder's
  physical side in right-to-left layouts.
- 2026-12-07: A Finder Preview pane lying over Finder that ends up behind
  Finder's window is ordered above it again on the next selection poll
  (ADR 0095).
- 2026-12-07: Finder Preview leaves overlap, or moves to another display, only
  8 points past the threshold, so a slow drag changes its placement once
  (ADR 0095).
- 2026-12-07: Finder Preview never moves or resizes Finder windows. The pane
  sits beside Finder when the visible frame has room and otherwise lies over
  Finder's right edge; its outer edge sets the width. Finder width records,
  their restore and the full-screen watch are removed, and turning the preview
  off withdraws a waiting consent request (ADR 0095).
- 2026-12-07: Superseded the same day by the decision that Finder Preview
  never moves or resizes Finder windows (ADR 0095). Previously: Finder Preview
  saves each Finder reservation before writing, settles it on the frame Finder
  reports, deletes it only after a confirmed restore, limits a restore to the
  current display, ties records to Finder's launch, drops records for closed
  windows and waits for full screen to end after tracking stops. The pane
  stays within the visible frame's height.
- 2026-12-07: Finder Preview keeps only the newest queued selection read and
  carries a waiting consent request into it, records a Finder item whose URL
  fails as missing, keeps Space and the first media load away from the
  outgoing viewer and reloads a changing file at most once a second.
- 2026-12-07: Finder Preview skips selected items that have no local file URL
  instead of failing the whole selection, and still counts them.
- 2026-12-07: The outgoing Finder Preview stops taking actions and stops its
  media as soon as the selection changes.
- 2026-12-07: Finder Preview shows aliases and symbolic links with the system
  preview.
- 2026-12-07: Finder Preview runs the newest selection read requested while
  another is in flight instead of dropping it.
- 2026-12-07: Finder Preview reloads the selected file when it changes at the
  same path and retries a failed read once the file changes or becomes
  readable.
- 2026-12-07: The first Finder Preview placement keeps the pane on the chosen
  display when the Finder window spans two displays.
- 2026-12-07: Superseded the same day by the decision that Finder Preview
  never moves or resizes Finder windows (ADR 0095). Previously: Finder Preview
  returns only the width it took, keeps that debt through moves and height
  changes, records only accepted writes and keeps an unreturned reservation
  across Accessibility loss, full screen and an unexpected exit instead of
  narrowing Finder again.
- 2026-12-07: Join gain-map photos using their SDR bases, accept generic HEIF photos, use PNG above the JPEG edge limit and name refused inputs (ADR 0099).

- 2026-12-07: Add Join Images under More with vertical, horizontal and grid layouts (ADR 0099).


- 2026-12-07: Annotation blending in encoded sRGB also applies to existing
  rectangles, arrows and text in photos and videos: their translucent,
  anti-aliased edges render darker (a 50% black edge over white moves from 188
  to 127). Fully opaque pixels and all redactions are unchanged (ADR 0098).
- 2026-12-07: Markup blends annotations in encoded sRGB and seeds pencil grain
  per stroke, strokes share the 100,000-point budget, the eraser and the ruler
  act only on what is shown, a selected redaction changes style in place and
  focused controls keep their keys (ADR 0098).
- 2026-12-07: The menu bar adds Pick Color from Screen, copying HEX with RGB
  and HSL for the last pick (ADR 0098).
- 2026-12-07: Markup adds pen, marker and pencil strokes rendered with
  PencilKit inside the engine, an eraser that removes whole strokes only and a
  ruler that strokes follow (ADR 0098).
- 2026-12-07: Markup tools move from the inspector to a floating palette with
  a colour well, an Add menu, ellipses, plain lines, in-place text and five
  sizes. Photo Markup hides the inspector; markup holds up to 500 items
  (ADR 0098).
- 2026-12-07: Remove JAR decompilation, Java discovery and bundled CFR (ADR 0094).

- 2026-12-07: Retire finishing recipes and their settings page (ADR 0094).

- 2026-12-07: Remove the standalone SVG tracing window. Convert retains both SVG modes (ADR 0094).

- 2026-12-03: Update the isolated media runtime to FFmpeg 9.0.3,
  OpenSSL 3.5.10 and dav1d 1.5.5 for upstream security and reliability fixes.
- 2026-12-03: Bind the installer to the signed release DMG and publish a
  detached installer signature for verification before Terminal installation.
  Verify any installed copy before replacement (ADR 0090).
- 2026-12-03: Welcome and the menu bar turn the Finder extension on in place
  through pluginkit and confirm it by reading the state back. Folder access
  and Full Disk Access leave Welcome for Settings (ADR 0091).
- 2026-12-03: Update yt-dlp to 2026.11.23, precompile its startup imports and
  resolve standalone media during transfer. Fetch up to four fragments concurrently (ADR 0092).
- 2026-12-03: Update libaom to 3.15.3 for an AV1 encoder integer overflow
  fix and update the native dav1d decoder to 1.5.5.

- 2026-12-03: Update toml++ to 3.5.1 for parser fixes and accept TOML 1.1
  inputs through the owned bridge (ADR 0093).

- 2026-12-03: Update the HatchZip helper's Rust Zstandard crates to bundle
  Zstandard 1.6.0 for CVE-2026-124851 and include the BSD-2-Clause notice.

- 2026-12-03: Update libarchive to 3.8.11 and its linked zstd to 1.6.0,
  including the zstd streaming decompression fix for CVE-2026-124851.

- 2026-12-03: Update libjxl to 0.13.0 and use its Brotli 1.2.1 pin for
  CVE-2026-111497 and JPEG XL memory-safety fixes.

- 2026-12-03: Remove Cut and Move Here from the Finder commands and remove
  the `files.move` operation. Saved menu arrangements drop those commands,
  and existing move history stays undoable (ADR 0087).

- 2026-12-03: Reserve space in Finder for the preview, resize the shared
  divider and follow both panels from the tracked WindowServer frame (ADR 0088).

- 2026-12-03: Add PDF password, watermark and page-number operations, image
  backdrop, GIF and frame operations, video frame extraction, text line tools
  and comparison, and Base64, all under More (ADR 0089).

- 2026-11-25: Decode local video and audio that the native engine cannot read
  through the bundled LGPL `ffmpeg` and `ffprobe` into a staged intermediate,
  verified against the original by one fixed fact list, with hardened
  invocations, typed child failures and live disk checks. A fallback-backed
  input never replaces its original; losses it cannot carry are warned.
  Finder Preview's Convert and Play uses the fallback only after the button is
  pressed. This extends the isolated FFmpeg exception beyond downloads and MP3
  encoding (section 25.3, ADR 0082).

- 2026-11-25: Register only in-process gzip, bzip2, xz and zstd archive filters
  and the supported formats. Decode non-UTF-8 entry names archive-wide as
  strict CP932 when Japanese is a preferred language, otherwise CP437 for ZIP
  and a refusal for TAR. Route new CP932 Finder extractions through the native
  staged extractor, which keeps the archive; paused HatchZip sessions resume
  on the route they started with. Native extraction refuses entries that
  would become the same file on the destination volume (ADR 0083).

- 2026-11-25: List ZIP, TAR, compressed TAR and single compressed files in
  Finder Preview in process, with fixed entry, name, decoded-byte and time
  limits; 7z and RAR keep Quick Look. Add the Archives file type (ADR 0085).

- 2026-11-25: Highlight 47 languages in Finder Preview with declarative
  grammars, route Makefile, Dockerfile and similar names to the text viewer,
  tint whole diff rows, and mark hidden and direction-changing characters with
  a notice for bidirectional and tag characters (ADR 0084). Show CSV and TSV as
  a sortable, searchable table, and switch between the faces of a font
  collection.

- 2026-11-25: Expose the editor timeline to VoiceOver with segment actions, add
  C to select the segment under the playhead, follow the playhead during
  playback only while it was visible, count photo zoom in real pixels with Fit,
  100%, 200% and 400%, and state the reason on disabled editor controls.

- 2026-11-25: Group the Settings sidebar, rename Text to Text & PDF, add
  Options… for Open Terminal Here and New File, and add If some content can’t
  be kept (Ask, or Save without it for new files only; Replace always asks)
  (ADR 0086). Quote current setting, menu and Welcome names after the copy
  pass, and require complete Japanese catalogs.

- 2026-11-24: Add a display-only Finder storage bar over Finder's own status
  bar, shown only while Finder shows it. It reads volume capacity from the
  startup disk's resource values or the mount table, shows the selection count
  only, leaves the icon-size slider uncovered in icon view, and shares Finder
  Preview's tracker and selection poll (ADR 0076).

- 2026-11-24: Add Settings > General switches for automatic update checks and
  the menu-bar status item and its Recent block, all on. Reopening MacEase
  reaches Settings while the status item is hidden (ADR 0081).

- 2026-11-24: Add the Finder commands New File, Cut, Move Here, Copy Path and
  Open Terminal Here. Moves on one volume rename with Undo; moves to another
  volume copy, verify and keep the original (ADR 0080).

- 2026-11-24: Publish files exclusively through one step that falls back to an
  exclusive reservation and rename where `RENAME_EXCL` is unsupported, so new
  files and grouped outputs work on exFAT and FAT32 (ADR 0080).

- 2026-11-24: Replace fixed primary groups and Show at Top Level with a
  user-arranged menu per scope (Finder Menu, MacEase Menu, More, Hidden),
  menu.json schema 4 with ordered commands and a length-prefixed catalog hash,
  build-bound item tags, and a one-time migration of legacy placements
  (ADR 0079).

- 2026-11-24: Write the DMG install window as a `.DS_Store` without Finder
  scripting, over a pale designed background (ADR 0078).

- 2026-11-24: Open all media with external references forbidden through one
  constructor; QuickTime reference movies are refused everywhere (ADR 0077).

- 2026-11-24: Ask per file, per kind and per file version before leaving out
  content an output cannot carry, instead of refusing, in Activity, the editor,
  Audio Trim, Finishing Recipes and Audio Enhancement. Carry AVFoundation
  timecode natively in timing-preserving MOV outputs (ADR 0075).

- 2026-11-24: Replace Finder Preview's script and network toggles with three
  HTML states (Source, static view-only Preview, interactive with network),
  bound to the file version, with quarantine overriding Trusted Folders and a
  layered offline guard for static pages (ADR 0073).

- 2026-11-24: Make Finder Preview a setting-driven, content-only panel with a
  single top bar, per-kind viewers for text, HTML, Markdown, JSON, plists, SVG,
  fonts, images, audio, video and PDF, content identification, Find, and
  Settings > Finder Windows. Remove Information rows, folder totals, the action
  bar and text editing; old `text.edit` history remains undoable (ADR 0072).

- 2026-11-24: Add editor Save Frame, Freeze Frame and Reverse; reverse renders
  segments up to 60 seconds once into a staged intermediate and saves through
  the joined H.264 path (ADR 0071).

- 2026-11-24: Add editor markup (mosaic, blur and solid redaction; box, arrow
  and text) stored in source-canvas coordinates, with redaction rendered before
  geometry and annotations after colour (ADR 0070).

- 2026-11-24: Add editor Remove Silence and single-song background music with
  a fixed one-second end fade and stamp-checked saves.

- 2026-11-24: Use a 60,000 time scale for editor preview compositions so
  preview audio continues after cuts and replays.

- 2026-11-24: Require a solver-only QuickJS CLI without native I/O modules, with
  real capability-denial checks in builds and tests (ADR 0074).

- 2026-11-24: Strip debug/local symbols from media/audio helpers before signing,
  preserving executable sections and exports (ADR 0074).

- 2026-11-24: Omit Python GUI/bootstrap packages, certifi tests and bytecode
  caches while retaining runtime modules and source (ADR 0074).

- 2026-11-24: Replace Node with source-built QuickJS-NG 0.18.0, remove its JIT
  exception, and confine solver temporary files to request staging (ADR 0074).

- 2026-11-24: Enable Hardened Runtime with measured, per-executable exceptions
  and host Finder Automation access; preserve the unsandboxed host and
  self-signed, unnotarized distribution (ADR 0069).

- 2026-11-17: Request Finder Automation authorization before timed selection
  reads so the system consent dialog can remain open (ADR 0068).

- 2026-11-17: Add Finder Preview text editing with loaded-stamp Replace saves,
  original encoding/BOM and line endings, explicit UTF-8 confirmation, local
  buffer undo/find, Activity/Undo and dirty-buffer close/quit protection. Empty
  buffers remain prohibited by section 3.5. Extend unpublished ADR 0067.

- 2026-11-17: Redesign Finder Preview as a light, flush-docked panel with an
  always-visible close button, Show/Hide menu titles, outer-edge resizing,
  aspect-sized previews, Information rows and an icon action bar; fix the
  undocked window collapsing to its content's ideal size (ADR 0067).

- 2026-11-17: Extend Finder Preview with read-only text, web, structured-document,
  image, media and PDF viewers, bounded text decoding and opt-in HTML permissions
  (ADR 0067). Native execution remains unverified.

- 2026-11-17: Add authenticated Finder Preview, a docked host Quick Look panel
  with selection following, permission guidance and generic folder summaries
  (ADR 0067).

- 2026-11-17: Pin gallery-dl 1.32.20 and Node 26.13.1. At that point the other
  pins included yt-dlp 2026.10.26, HatchZip 0.1.10, FFmpeg 9.0.2, CPython 3.14.10
  and OpenSSL 3.5.9.

- 2026-11-17: Remove saved photos from partially completed editor sessions,
  preserve remaining edits for retry after failure or cancellation, block editor
  shortcuts while saving, and deliver individual download outcomes immediately
  (ADR 0066).

- 2026-11-17: Keep the download window open with per-item status, Retry and a
  per-window destination; Return downloads listed results. Add M4A/MP3 quality.
  Keep the editor open while saving, move Reset All into Undo, separate export
  settings, use timecode and one speed control (ADR 0066).

- 2026-11-17: Add a blue Finder update item and one shared Update window with
  installation instructions and extension settings access (ADR 0065).

- 2026-11-17: Present successful results before secondary notes, keep notification
  notes count-only, and expose failure diagnostics in Activity Details with
  actionable localized headlines (ADR 0064).

- 2026-11-17: Add fixed primary Finder groups, More and group placement settings;
  remove legacy video Trim, Copy as Base64, Inspect Source and natural-language
  AI plans. Preserve historical Trim Undo and download provenance (ADR 0063).

- 2026-11-17: Declare one **MacEase…** Services item in Release builds only,
  keep the folder download item titled **yt-dlp…**, and record Quick Look preview limits (ADR 0062).

- 2026-11-17: Choose photo/video editor output mode per save through a split
  Save button, sharing one settings snapshot for naming and execution (ADR 0061).

- 2026-11-14: Run package acceptance suites sequentially without changing test
  assertions or their internal concurrency (ADR 0060).

- 2026-11-14: Update the isolated HatchZip core to 0.1.10, preserve the
  archive format scope and review current download runtime pins (ADR 0059).

- 2026-11-14: Dismiss completed Activity and notification results without
  affecting jobs, history, or Undo; repeat available-update notices daily and
  keep an update indicator in the menu bar (ADR 0058).

- 2026-11-05: Record implemented v3 toolkit limits, bundled model resources and
  license/source boundaries, gallery source records, QR HTTP lifetime, standard
  age protection and HatchZip 0.1.9. Keep integrated release acceptance pending
  and the ADR 0048 future VoiceOver exclusion unchanged (ADR 0057).

- 2026-11-05: Specify v3.0 acquisition, temporary local sharing, local enhancement,
  related-file discovery, encryption and authorized release delivery (ADR 0057).

- 2026-11-05: Copy native AAC and other non-Opus audio into Matroska with
  CodecDelay, DiscardPadding and the AAC core/SBR rates, and apply CodecDelay
  when decoding Matroska audio (ADR 0056).

- 2026-11-05: Add segment and audio-trim fades, video waveform lanes, loop and
  J/K/L shuttle playback, and yt-dlp link dropping, clipboard suggestions and
  thumbnails (ADR 0055).

- 2026-11-05: Decode HE-AAC tracks at their output layer, and give the photo/video
  editor, audio trim and download windows familiar editing layouts (ADR 0054).

- 2026-11-05: Preserve extracted audio, replace local MP3 encoding with an isolated
  LGPL executable, unify timeline interactions and harden downloads. Delivery is
  commit/push only, with no release publication (ADR 0053).

- 2026-11-05: Add isolated media downloads, measured two-second Activity and
  official-site update actions while retaining MIT and Apple Silicon (ADR 0052).

- 2026-11-02: Disable automatic Activity display by default and after reset,
  retaining manual access and existing saved choices (ADR 0051).
- 2026-11-02: Sign and verify the DMG container before computing its checksum,
  retaining the existing identity and unnotarized distribution (ADR 0050).
- 2026-11-02: Adopt owner-authorized balanced PNG target compression, using
  measured sizes for earlier downscaling, checking palette fidelity and falling
  back to full-color resizing instead of exhaustive maximum-effort searches
  (ADR 0049). Keep GIF dithering settings out of PNG processing.
- 2026-11-02: Accept observed resident memory around 1.56 GB, prioritize the
  requested few-second compression experience, and extend the VoiceOver scope
  exclusion to future work (ADR 0048).
- 2026-11-02: Remove VoiceOver support and verification from v2.1 scope at the
  owner's explicit request; preserve native labels and all other acceptance
  requirements (ADR 0047).
- 2026-11-02: Reuse lossless PNG filtering, preserve ordered results with
  bounded concurrent maximum-filter attempts, remove full-frame RGB copies
  and release mapped palette workspaces without changing quality or acceptance limits
  (ADR 0046).
- 2026-11-02: Approve v2.1 compression and UI stabilization, session-only image
  result comparison and failure-only retry, matched performance gates and
  three independent review rounds before publication (ADR 0045).
- 2026-11-02: Bound concurrent PNG palette candidates by the existing memory
  budget, release temporary buffers between scales, and correct premature
  palette truncation without changing resolution or selection priorities
  (ADR 0045).
- 2026-11-02: Reuse exact PNG pixels across lossless and palette attempts,
  avoid result-only raster copies and remove duplicate filter-zero row copies
  without changing decoded pixels or compression priorities (ADR 0045).
- 2026-11-02: Release PNG filter and compressed-output workspaces through
  scoped anonymous mappings, retaining only actual encoded bytes and keeping
  the existing memory budget (ADR 0045).
- 2026-11-02: Remove repeated static-PNG failure searches used only for a
  minimum-size estimate; retain verified target failure, original protection
  and editable retry without an invented minimum (ADR 0045).

- 2026-11-01: Record the owner's v2.0.0-only VoiceOver acceptance exclusion;
  actual reading/navigation remains unverified. The macOS 26 VM smoke check
  passed and is not excluded. Retain all other release gates (ADR 0044).

- 2026-11-01: Approve v2 automatic organization, batch photo editing,
  multi-source video editing, PDF page editing and finishing recipes, with
  durable move recovery, local classification, existing-data compatibility,
  measured optimization and three independent review rounds (ADR 0043).

- 2026-10-30: Extend the owner-approved VoiceOver and macOS 26 VM visual
  acceptance exclusions to v1.4.0. Both remain unverified; all other checks
  and tagged-source packaging remain required before publication (ADR 0042).

- 2026-10-30: Add immediate in-place HatchZip extraction with durable pause/resume
  and RAR-only ordinary extraction; reorder media menus. Add single-source segment
  splitting, deletion, duplication, reordering and per-segment settings, remove
  editor histograms/keyframe mode/ticks, and retain a prepared video surface
  (ADRs 0040 and 0041).

- 2026-10-30: Add the shared photo/video editor, direct manipulation, color and
  geometry processing, forced derived SDR for HDR color edits and v1.3.0
  acceptance/release requirements. Extend the explicit VoiceOver and macOS 26
  VM exclusions; both remain unverified (ADR 0039).

- 2026-10-28: Extend the owner-approved VoiceOver and macOS 26 VM visual
  acceptance exclusions to v1.2.0; retain unverified status (ADR 0038).

- 2026-10-28: Add low-resolution image/video presets, pitch-preserving video
  speed and combined editing, explicit Finder folder registration and a native
  Services fallback for iCloud-managed locations (ADR 0037). Release 1.2.0 is
  published locally after real-Mac checks and independent reviews; CI remains
  disabled.

- 2026-10-26: Exclude actual VoiceOver operation and the final macOS 26 VM
  visual check from v1.1.0 mandatory acceptance by owner instruction. Preserve
  their unverified status and the remaining local publication gates (ADR 0036).

- 2026-10-26: Add static-PNG SVG comparison and selective ZIP browsing with
  window-owned staging and snapshot-checked exports. Continue the approved
  local release validation policy for v1.1.0 (ADR 0035).

- 2026-10-23: Keep successful file warnings out of Activity problem counts,
  group repeated warnings, and retain file details (ADR 0034).

- 2026-10-23: Register mounted Finder volume roots explicitly and refresh on
  mount, unmount and rename; `/` alone misses separate volumes (ADR 0033).

- 2026-10-23: Replace whole-key natural JSON comparison with bounded,
  disk-backed ICU comparison while preserving existing ordering (ADR 0032).

- 2026-10-23: Accept Darwin kernel resident high-water measurements of the
  actual Release app when Instruments recording is unavailable (ADR 0031).

- 2026-10-23: Use the available M5/macOS 27 physical Mac and macOS 26 VM
  for v1.0.0 acceptance, as approved by the owner (ADR 0030).

- 2026-10-23: Stream JSON formatting and use external sorting without a total-file
  cap; preserve UTF-8 chunk-boundary U+FEFF (ADR 0029).

- 2026-10-23: Regenerate notices during DMG packaging and document local
  validation when hosted CI is unavailable or waived (ADR 0028).

- 2026-10-22: Adopt the Context Page icon family for the app icon, menu bar
  and Finder root glyph; add a menu bar attention state and per-state VoiceOver
  labels (ADR 0027).

- 2026-10-22: Ignore Matroska ENCODER, DURATION and statistics SimpleTags
  in metadata loss checks; user tags such as TITLE stay protected.

- 2026-10-22: Treat standard FLV onMetaData technical and encoder fields as
  regenerated so ordinary FLV files are not refused; user fields stay protected.

- 2026-10-22: Refuse INI global keys matching section names with the
  offending path before JSON or XML output.

- 2026-10-22: Apply signed padding across Matroska laces and preserve track
  enabled states through Matroska/WebM and native video outputs.

- 2026-10-22: Apply OpusHead output gain when decoding Matroska and WebM audio.

- 2026-10-22: Preserve exact Matroska lace timing; keep unresolved laces as
  continuations and refuse them inline only where a path needs timestamps.

- 2026-10-22: Preserve 16-bit SDR precision and budget drawing canvases.

- 2026-10-22: Preserve native video crop and pixel aspect in Matroska copies;
  share sample-count continuity across PCM copying and audio re-encoding
  (ADR 0026).

- 2026-10-22: Preserve Matroska display geometry in supported copies and
  re-encodes; disclose unsupported loss and refuse Replace before staging
  (ADR 0026).

- 2026-10-22: Block later file commits after history persistence fails until
  pending history synchronizes successfully (ADR 0020).

- 2026-10-22: Refuse duplicate JSON row keys in CSV and conflicting XML text
  or attribute names with the offending path.

- 2026-10-22: Detect Matroska track names and BCP47 language loss; retain
  lossless extraction precision and PCM presentation timing.

- 2026-10-22: Refuse lossless audio transforms above 24-bit integer or
  32-bit float source precision before staging.

- 2026-10-22: Refuse audio metadata loss on replacement and lossless 32-bit
  integer transforms before staging; warn about metadata loss when saving a
  new file.

- 2026-10-22: Preserve alpha during arbitrary video rotation, detect Matroska
  user tags, tone-map HDR thumbnails, and enforce metadata protection during
  explicit SDR conversion (ADR 0026).

- 2026-10-22: Preserve video alpha in compression, PQ/HLG in ordinary
  re-encodes, and metadata and track attributes in native outputs; disclose
  unsupported new-file property loss and refuse replacement. Derived exports
  always warn; encoding provenance and singleton groups are not losses.
  Dolby Vision 8.4 new-file edits keep the HLG base layer (ADR 0026).

- 2026-10-22: Keep complete dotted folder names when naming compressed
  archives, including `project.v1.zip` (ADR 0025).

- 2026-10-22: Enforce disclosed image metadata loss in new-file mode and
  refusal before replacement, preserve TIFF metadata per page during ordinary
  edits, use the output limit when verifying generated TOML, and detect pipe
  CSV delimiters outside quoted fields.

- 2026-10-22: Apply container-specific audio copy timing. Preserve native edit
  lists and Opus delay metadata; align other copied audio to whole packets on
  the presentation timeline without negative starts (ADR 0024).

- 2026-10-22: Preserve native audio priming and presentation timing across
  packet-copy paths; refuse rate-changing audio edits (ADR 0023).

- 2026-10-22: Strip TIFF metadata per page and inspect every page before
  skipping. Bound repeated binary-plist values during JSON traversal and
  generation. Restrict video SDR input to MOV, MP4, and M4V (ADR 0022).

- 2026-10-22: Stream text encoding, line-ending transforms and verification;
  bound Shift_JIS grapheme retention, stream JSON serialization and record
  remaining parser-memory limits (ADR 0021). Drain eager-input read pools and
  remove registered test support folders at process exit.

- 2026-10-22: Journal Trash-backed history deltas with immediate synchronization,
  checkpointed replay and atomic compaction, preserving undo, stamps and
  100-batch retention while making per-batch history writes linear (ADR 0020).

- 2026-10-21: Apply explicit image property-loss warnings in new-file mode,
  configured-background flattening, shared HDR-to-SDR tone mapping, and typed
  replacement refusals across image outputs. Treat dangling symlinks as occupied
  names and advance every collision retry (ADR 0019).

- 2026-10-22: Bound YAML alias-expanded scalar and key bytes before composition
  and JSON output during cancellable writing. Detect duplicate XML plist keys
  before Foundation decoding without entity expansion (ADR 0018).

- 2026-10-22: Retain failed staging removals for later recovery and wait up to
  five seconds for cancelled jobs during normal quit, while preserving accepted
  undo requests and the history termination barrier (ADR 0017).

- 2026-10-21: Record measured section 16 memory, idle and storage results.
  Chunked file reads no longer accumulate whole files, text line-ending and
  UTF-16 conversions drop redundant copies, Images to PDF streams pages instead
  of refusing large selections, and release DMGs use LZMA (ULMO).

- 2026-10-21: Replace TOMLKit with vendored toml++ 3.4.0 behind an owned C
  bridge, preserving typed mappings and limits while releasing conversion
  allocations. Pin source provenance and add repeated-conversion resident
  memory regression checks (ADR 0016).

- 2026-10-21: Expose ALAC audio extraction and CAF codec targets; classify
  AIFF-C, PSD composites, and capability-gated TGA; export every PDF page to
  TIFF at the saved DPI; refuse frame/page loss and retain finite animation
  loop counts (ADR 0015). PSD and PDF exports always retain their sources.

- 2026-10-21: Add Markdown HTML/PDF through swift-cmark 0.9.0, YAML/JSON
  through Yams 6.2.2, and TOML/JSON through TOMLKit 0.6.0 with exact pins,
  committed resolution, generated notices, and bounded typed mappings (ADR 0014).

- 2026-10-21: Add bounded document PDF/TXT, offline HTML PDF/rendered TXT,
  typed plist/JSON, and plain-text SRT/WebVTT conversions through Finder and
  Derived commits. Document fidelity, resource, and mapping limits (ADR 0014).
  Markdown HTML/PDF and YAML/TOML mappings await verified package integration.

- 2026-10-21: Wire the new folder, text and menu settings into Settings: duplicate filters and keep
  policy, exclusion rules per scope, OCR file encoding, custom Shift_JIS
  substitute, JSON sort options, SVG mode, PDF page layout, and editable menu
  values with inline validation and reset. Duplicate, Empty Folders, and Analyze
  scans run in Activity; Analyze exports in five formats and combines roots.
  Activity counts skips separately from problems. The sidebar page is named
  Text Recognition & AI.

- 2026-10-21: Implement U5 engine settings for verified duplicate filters and
  automatic Trash retention, shared feature exclusions, OCR encodings and
  substitution warnings, embedded-PNG SVG, loose PDF page images, editable
  catalog slots, and SHA-1/SHA-512 leaves. Settings controls are wired separately.

- 2026-10-21: Drop SDR-to-HDR conversion from the target; HDR-to-SDR stays.
  Prefer proven, license-compatible libraries and components over custom
  implementations when they give a better result (ADR 0013).

- 2026-10-21: Adopt the Flect-style menu-first target v1, schema-2 preset
  groups and selection pruning, essential panels, Activity feedback, sidebar
  Settings, per-preset visibility, and single Welcome/open routing. Default
  transforms to collision-safe new files with Undo; retain optional safe
  Replace. Expand functional and conversion scope, define HDR-to-SDR and the
  experimental SDR-to-HDR quality gate, and permit copyleft source study
  without code reuse. See `adr/0013-flect-style-menu-first-direction.md`.

- 2026-10-21: Compare structured HDR calibration by value, decode ISO RGB
  auxiliary rasters through Core Image, and normalize gain-map orientation
  independently from the base image
  (`adr/0012-gain-map-calibration-and-raster-decoding.md`).

- 2026-10-21: Preserve ISO and Apple HDR gain-map geometry and calibration
  across supported JPEG/HEIC edits. Refuse unsupported map transformations
  before replacement. Accept engine-written 3.0/5.0 AAC layouts; retain the
  typed guard for center-surround AAC 4.0 after codec verification (ADR 0010).

- 2026-10-21: Accept RF64/BW64 WAV inputs with ds64 size checks. Permit
  unlocked encrypted PDFs for Derived operations according to permissions,
  while retaining encrypted replacement refusal. Honor edited video preset
  containers and codecs with save-time and runtime validation (ADR 0010).

- 2026-10-21: Stream animated image edits and compression passes instead of
  retaining every decoded frame. Border trimming retains only union bounds;
  frame timing and per-frame allocation checks remain intact (ADR 0010).

- 2026-10-21: Separate still-frame, retained-image and encoded-input budgets.
  PDF page export releases completed pages. Transformation and encoder
  workspace checks replace the global ten-copy assumption. Generic 200 MP
  operation support still requires tiled processing (ADR 0010).

- 2026-10-21: Multi-image decode and PDF rendering enforce cumulative pixel
  budgets; ICO rejects shared ranges and its fallback keeps one image.
  Video edits preserve display mirroring and reject unsupported source
  matrices before replacement (ADR 0010).

- 2026-10-21: Non-finite samples and invalid numeric parameters fail safely.
  Media replacements reject unpreserved streams before writing (ADR 0010).
  All commit modes and undo check cancellation inside file coordination.

- 2026-10-21: Chained Ogg inputs fail before writing and retain the original
  (ADR 0010). Input validation rejects special filesystem entries before
  operation or preview reads.

- 2026-10-21: Audio replacements preserve supported speaker layouts, video
  edits preserve supported alpha, and AVI index traversal rejects overlapping
  references and enforces cumulative budgets (ADR 0010).

- 2026-10-21: Output stamps are captured before commit coordination ends.
  Report saving and Analyze export choose a destination, retain colliding
  files, and record Derived outputs for undo. Timestamp arithmetic rejects
  overflow, and audio silence synthesis has a cumulative cap (ADR 0011).

- 2026-10-20: Initial specification after chat discussion, Finder Sync spikes on
  macOS 27.0.1, and an independent review.
- 2026-10-20: Same-name replace clones into staging instead of a hidden sibling
  (ADR 0007). skcms listed with libjxl. Preset schema uses `formats`, an
  `aspect` range object and `quality`, which the default table needs. The
  `xcode-27` runner image is generally available.
- 2026-10-20: In-house codec tuning recorded (ADR 0008): lightness-weighted
  lossy PNG palettes, ordered dithering as the GIF default, LZW with deferred
  clears and dictionary-aware dithering.
- 2026-10-20: MP3 encoder design and table provenance recorded (ADR 0009).
- 2026-10-21: Platform-driven adjustments recorded (ADR 0010): video target
  size steps down after a persistent miss,
  archive path checks replace `SECURE_NOABSOLUTEPATHS`, HEIC metadata strip
  re-encodes, MP3 below 128 kbps compresses to AAC,
  and the language switch asks first.
- 2026-10-21: Subtitles and Extract audio panels added; a bitrate chosen in the latter always re-encodes. The video
  Background panel offers the person and subject masks only.
- 2026-10-21: Video replace operations reject multiple video or audio tracks
  before writing so additional tracks cannot be lost (ADR 0010).
- 2026-10-21: Commit and undo stamps recorded (ADR 0011): scan checks before
  replace, bounded folder summaries, rename identity checks, safe skips for
  missing or incomplete stamps, and history retained after case-change failure.
- 2026-10-21: Undo shares commit serialization, refuses running batches and
  verifies Trash identity. Backup records save immediately, and normal quit
  waits for a sealed history flush (ADR 0011).
