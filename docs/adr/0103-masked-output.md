# ADR 0103: Masked output

Date: 2026-12-07
Status: Accepted

## Context

ADR 0101 closed the paths by which covered pixels reached saved pixels. A
third review then found the covered picture outside the pixels: a photo saved
with its whole frame covered still held the original as an XMP thumbnail, an
MP4 kept it as cover art, Replace carried a 2,520-byte JPEG planted in an
extended attribute of the original to the new file, and an HDR photo was
tone-mapped by a headroom measured on unmasked pixels, so changing only covered
pixels changed 24,576 bytes elsewhere in the SDR output. Reviewing one leak at a
time had not converged.

## Decision

An edit whose overlays contain a redaction (solid, mosaic or blur) is saved as
masked output. `MaskedOutput.hides` is the only test for it; photo, video,
joined video and frame-still saves ask it and mark their staged files, and the
committer reads the mark. Masked output inherits only what is listed below as
kept. Everything else is dropped or regenerated from the masked pixels.

Inherited image metadata passes an allow-list into a fresh metadata object: the
TIFF, EXIF (with GPS), EXIF-EX, aux, Dublin Core, Photoshop and IPTC Core
schemas, and the creation, modification and metadata dates, creator tool,
rating and label of the XMP basic schema. A fresh object also leaves maker
notes behind. Video keeps only text, number and date items at file and track
level, except the Live Photo content identifier. The commit uses new file
metadata only.

| Channel | Verdict | Enforced in | Test |
|---|---|---|---|
| Decoded pixels | Regenerated from masked pixels | ADR 0101 stage | RedactionPropertyTests |
| Auto-enhance analysis | Regenerated from masked pixels | `PhotoEditing.image` | RedactionPropertyTests |
| HDR headroom and tone mapping of photos | Regenerated from masked pixels | `ImageDocument.masked`, `ImageSDR.toneMapped` | `hdrPhotosDifferingOnlyUnderSolidMasksSaveIdenticalSDR` |
| Local adjustments (highlights, shadows, noise reduction, sharpness) | Regenerated from masked pixels within their radius | ADR 0101 stage | RedactionPropertyTests |
| White balance, colour sliders, styles | Cannot carry picture content: user values, fixed filters | — | — |
| Crop suggestions, Vision requests | Cannot carry: no save path of the editor runs them | — | — |
| EXIF IFD1 and JFIF thumbnails, Photoshop IRB thumbnail, MPF images | Cannot carry: outputs are encoded from pixels and a metadata object, with no thumbnail | `ImageEncoder` | canary EXIF thumbnail, gain map |
| MakerNote previews | Dropped when a mask exists | `MaskedOutput.metadata` | canary photo |
| XMP thumbnails, `xmpGImg`, GImage and GDepth data, unknown schemas | Dropped when a mask exists | `MaskedOutput.metadata` | canary photo |
| HEIF thumbnail items | Cannot carry: never written | `ImageEncoder` | canary HEIC |
| Gain maps | Dropped when a mask exists; output is SDR | `ImageDocument.masked` | canary JPEG and HEIC |
| Depth, disparity, portrait and semantic mattes | Cannot carry: never read | — | canary HEIC matte |
| Live Photo pairing | Dropped: maker notes and the video content identifier | `MaskedOutput` | canary MOV |
| Captions, titles, keywords, comments in metadata | Kept: written by people; MacEase writes none from pixels | `MaskedOutput.metadata` | canary video title |
| Video cover art and any binary item | Dropped when a mask exists | `MaskedOutput.items` | canary MP4, MOV, joined |
| Poster frame | Cannot carry: a time, not written by MacEase | — | — |
| Second, alternate, disabled and thumbnail video tracks | Cannot carry: files with more than one video or audio track are refused | `MediaInput` | `secondVideoTrackIsRefusedWithoutOutput` |
| Timed metadata, chapters and their images, Matroska attachments, subtitle and caption tracks (PGS, VobSub), data tracks | Dropped: never written, left out only with consent, never burned in | `requirePreservableStreams`, `Transcoder` | ActivitySessionTests consent cases |
| Timecode track | Cannot carry picture content; edits do not carry it | `NativeTimecodePlan` | — |
| Audio | Out of scope: masks are visual | — | — |
| Compressed sample copy | Cannot carry: a masked edit always has segments and re-encodes every frame | `VideoEdits.segmented` | canary decodes every frame |
| Frames outside a redaction's time range | Documented limit: the redaction covers only its range | `VideoTimeline` | — |
| Reversed-segment intermediate | Documented limit: an unmasked HEVC copy in the editor's staging, removed on unreverse, close or next launch | `VideoSegmentReverser`, `StagingArea` | — |
| Fallback intermediate of non-native containers | Documented limit: an unmasked copy in staging, removed at the end of the job or editor, or next launch | `StagedMediaFallback` | — |
| Extended attributes: resource fork, Finder info and custom icon, quarantine, `com.apple.metadata` | Dropped when a mask exists | `FileCommitter` (`.usingNewMetadataOnly`) | canary replace |
| Finder comment | Dropped when a mask exists | `FinderAttributes` | canary all paths |
| Finder tags, creation and modification dates | Kept: not content | `FinderAttributes` | canary photo |
| Staging and scratch files | Removed when the job ends; stale ones at next launch | `StagingArea` | canary leftover scan |
| History and undo records | Cannot carry: paths, sizes, dates and identities | `HistoryStore` | canary leftover scan |
| Quick Look thumbnails | MacEase writes none; system caches are outside it | — | — |
| Activity comparison previews | Cannot carry: offered only for Compress and Convert | `ActivitySession` | — |
| Original in Replace mode | Documented limit: in the Trash until emptied; Undo restores it | ADR 0007 | canary replace undo |
| Copy Edits | Same save path for each photo | `MediaEditing.photos` | canary two-photo batch |

The canary tests are the oracle. They plant random bytes and a random-noise
JPEG in every channel the platform lets a test write, save with a solid
redaction over the whole frame through every output path, then require that no
output byte range, decodable image, thumbnail, auxiliary image, metadata
picture, video frame, extended attribute or leftover staging, scratch or
history file holds them. They do not need to know where a channel is.

When a mask drops an XMP tag, a gain map or a video item, the item warns once
that previews, cover art and other embedded data were not kept.

## Consequences

A masked file is clean of the inventory above, not of everything: the
guarantees of ADR 0101 still stop at decoding, mosaic and blur keep block means
and blurred values, and the original stays in the Trash after Replace. Video
HDR is tone-mapped by the decoder before masking, with the stream's HDR
metadata, which the camera computed from whole frames. The editor's HDR photo
preview is tone-mapped by the unmasked photo's headroom; it is never saved.

Replace with a mask no longer keeps the original's extended attributes,
including quarantine and download origin. A masked HDR photo is masked in its
HDR encoding before tone mapping, so a blur or mosaic is computed in that
encoding.
