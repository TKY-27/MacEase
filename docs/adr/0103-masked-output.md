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

A fourth review then recovered the original from text fields of a fully masked
output. The first allow-list kept whole namespaces and every text, number or
date video item, so a Base64 JPEG in `exif:UserComment` or
`photoshop:UnknownOriginal`, the original's path in
`photoshop:DocumentAncestors`, an MP4 iTunes comment, an unknown `mdta` key and
a MOV's file URL survived to JPEG, PNG, TIFF, HEIC, MP4 and MOV outputs. Any
field that accepts free text can carry a picture, and so can a Finder tag: a
tag name held 4,000 Base64 characters.

A fifth probe then carried a picture through four carriers that are not
metadata fields: a 2,194-byte JPEG in a private tag of the source's ICC
profile survived to JPEG, TIFF and HEIC; a 3,721-byte `en-x-` extended
language tag carried a 1,652-byte JPEG in MOV and MP4; file, video-track and
audio-track items of the same listed fields added up to 4,332 bytes in a MOV;
and relative paths, padded absolute paths, `mailto:` and a variation selector
after a slash passed as short text, while five such fields held 2,560 bytes.
The principle since is that a masked save inherits nothing as raw bytes and
only a small, bounded amount of validated text.

## Decision

An edit whose overlays contain a redaction (solid, mosaic or blur) is saved as
masked output. `MaskedOutput.hides` is the only test for it; photo, video,
joined video and frame-still saves ask it and mark their staged files, and the
committer reads the mark. Masked output inherits only what is listed below as
kept. Everything else is dropped or regenerated from the masked pixels.

Inherited metadata is a closed list of named fields, kept as data in
`MaskedOutput` (a table of field to validator) and enforced in one place per
container family: `MaskedOutput.metadata` for every photo format and
`MaskedOutput.items` for file-level and track-level video items. Each kept
value is parsed and written again from the parsed parts, never copied as raw
bytes; anything unknown, structured beyond the listed shapes, too long or
invalid is dropped.

| Field | Validator |
|---|---|
| Capture and modification dates: `tiff:DateTime`, `exif:DateTimeOriginal`, `exif:DateTimeDigitized`, `xmp:CreateDate`, `xmp:ModifyDate`, `photoshop:DateCreated`, `exif:GPSTimeStamp` | ISO 8601 at any precision or EXIF `YYYY:MM:DD hh:mm:ss`, fields in range |
| Time zones and subseconds: `exif:OffsetTime*`, `exif:SubsecTime*` | `±hh:mm` up to 14 hours; one to nine digits |
| Orientation, pixel size, resolution: `tiff:Orientation`, `ImageWidth`, `ImageLength`, `XResolution`, `YResolution`, `ResolutionUnit`, `exif:PixelXDimension`, `PixelYDimension` | Whole numbers in range; resolutions as ratios. The encoder writes orientation 1, as applied |
| Colour: `exif:ColorSpace`, `photoshop:ICCProfile` (name) | Whole number; the name of the system profile MacEase embeds, from a list of three |
| Camera and lens: `tiff:Make`, `tiff:Model`, `exifEX:LensMake`, `exifEX:LensModel` | Short text |
| Exposure: `exif:ExposureTime`, `FNumber`, `ISOSpeedRatings`, `exifEX:PhotographicSensitivity`, `exif:FocalLength`, `FocalLenIn35mmFilm`, `Flash`, `MeteringMode`, `WhiteBalance`, `ExposureBiasValue`, `ExposureProgram` | Ratios, whole numbers in range, at most four ISO values, flash as its five known parts |
| GPS: latitude, longitude and their references, altitude and its reference, horizontal error | XMP coordinates and ratios. Kept because unmasked editor saves keep GPS and no setting removes it there |
| Video: creation date, make, model and ISO 6709 location as common, `mdta` and named `udta` items | One value per field across the file, video-track and audio-track scopes and all three aliases; dates as above, short text, location re-serialised without its CRS |
| Video track language | A three-letter ISO 639-2 code or `und`; never an extended language tag |

Short text is a camera or lens name: after trimming and normalising to NFC,
1 to 64 Unicode scalars, each a letter or decimal digit of any script, a space
or one of `. , - _ + ( ) / # & '`, never a default-ignorable scalar, combining
mark or variation selector, and with no word that holds two slashes, starts
with a slash or ends in a file extension after a slash. Colons, so schemes, and
`~` and `\` are not in the set. All short text of one output shares 256 UTF-8
bytes; a value that would exceed it is dropped. Software items are never
inherited: the encoder writes its own. The table is closed; a field joins it
only by a new decision.

The worst case of everything a masked output inherits as text, at each
validator's longest canonical form, is 873 bytes for a photo: seven dates of
35 bytes, three zones of 6, three subsecond runs of 9, whole numbers of 54
bytes together, seven ratios of 21 and a signed one of 22, four ISO values of
8, a flash structure of 17, two coordinates of 18, three choices of 19 bytes
together and the 256-byte name budget. For a video it is 338 bytes: one date
of 35, one location of 47 and the name budget. The colour profile is never
the source's: pixels whose profile is byte-equal to none of the system's are
converted to the narrowest of sRGB, Display P3 and Adobe RGB containing the
source's primaries, or Display P3 when none does, and that profile is embedded.

| Channel | Verdict | Enforced in | Test |
|---|---|---|---|
| Decoded pixels | Regenerated from masked pixels | ADR 0101 stage | RedactionPropertyTests |
| Auto-enhance analysis | Regenerated from masked pixels | `PhotoEditing.image` | RedactionPropertyTests |
| HDR headroom and tone mapping of photos | Regenerated from masked pixels | `ImageDocument.masked`, `ImageSDR.toneMapped` | `hdrPhotosDifferingOnlyUnderSolidMasksSaveIdenticalSDR` |
| Local adjustments (highlights, shadows, noise reduction, sharpness) | Regenerated from masked pixels within their radius | ADR 0101 stage | RedactionPropertyTests |
| White balance, colour sliders, styles | Cannot carry picture content: user values, fixed filters | — | — |
| Crop suggestions, Vision requests | Cannot carry: no save path of the editor runs them | — | — |
| Listed metadata fields | Kept, re-serialised and bounded | `MaskedOutput`, `InheritedValue` | canary photo and video, MaskedMetadataPropertyTests |
| Colour profile (ICC) bytes and private tags | Replaced by a system profile, pixels converted, unless already one | `ImageDocument.masked`, `MaskedOutput.colorSpace` | canary ICC private tag, `maskedPhotoEmbedsASystemProfileWithTheSameColours` |
| WebP and AVIF colour chunks | Cannot carry: written from the converted pixels' system profile | `WebPEncoder`, `AVIFEncoder` | — |
| Video colour | Cannot carry: primaries, transfer and matrix are enumerations; an ICC profile on source frames is not carried by the re-encode | `TimelineFrameEncodeStage` | canary video frames carry an ICC profile |
| Track language tags | Extended tag dropped, three-letter code kept | `VideoMetadata.load` | canary `en-x-` tag |
| Same field in several scopes or aliases | Inherited once per output, short text within 256 bytes | `MaskedOutput.items` | `videoKeepsEachListedFieldOnceWithinItsTextBound`, MaskedMetadataPropertyTests |
| TIFF private tags and IFDs, JPEG application segments, HEIF boxes | Cannot carry: outputs are encoded from pixels and the rebuilt metadata, never from the source file | `ImageEncoder` | canary photo |
| MP4 and MOV `uuid`, `free` and `skip` boxes, edit lists, handler names | Cannot carry: AVAssetWriter writes a new file from samples, listed items and track settings | `AssetWriterSink` | canary MP4, MOV |
| Track names, encoder, software and handler description strings | Dropped when a mask exists: not listed | `MaskedOutput.items`, `VideoMetadata` | canary unknown track item |
| Audio format description, channel layout, codec configuration | Cannot carry: masked edits re-encode audio from PCM | `VideoEdits.segmented`, `AudioEncodeStage` | — |
| Free text: comments, user comment, descriptions, captions, titles, keywords, IPTC | Dropped when a mask exists | `MaskedOutput.metadata` | canary photo, MaskedMetadataPropertyTests |
| Unknown keys in any namespace, structured and binary values | Dropped when a mask exists | `MaskedOutput.metadata` | canary `photoshop:UnknownOriginal`, `canary:*` |
| Document history, ancestry, identifiers, file names, paths, URLs | Dropped when a mask exists | `MaskedOutput.metadata`, `InheritedValue` | canary path and URL needles |
| EXIF IFD1 and JFIF thumbnails, Photoshop IRB thumbnail, MPF images | Cannot carry: outputs are encoded from pixels and a metadata object, with no thumbnail | `ImageEncoder` | canary EXIF thumbnail, gain map |
| MakerNote | Dropped when a mask exists: a fresh metadata object has none | `MaskedOutput.metadata` | canary Apple maker note |
| XMP thumbnails, `xmpGImg`, GImage and GDepth data, extended XMP | Dropped when a mask exists | `MaskedOutput.metadata` | canary photo, 96 KB extended XMP |
| PNG text and ancillary chunks | Cannot carry: PNGs are encoded from pixels and the listed metadata only | `ImageEncoder` | canary tEXt, zTXt, compressed iTXt, private chunk |
| HEIF item properties and thumbnail items | Cannot carry: never written | `ImageEncoder` | canary HEIC; arbitrary properties cannot be planted through ImageIO |
| Gain maps | Dropped when a mask exists; output is SDR | `ImageDocument.masked` | canary JPEG and HEIC |
| Depth, disparity, portrait and semantic mattes | Cannot carry: never read | — | canary HEIC matte |
| Live Photo pairing | Dropped: maker notes and the video content identifier | `MaskedOutput` | canary MOV |
| Video cover art, iTunes and unknown `mdta` items, other QuickTime user data, at file and track level | Dropped when a mask exists | `MaskedOutput.items` | canary MP4, MOV, joined |
| Poster frame | Cannot carry: a time, not written by MacEase | — | — |
| Second, alternate, disabled and thumbnail video tracks | Cannot carry: files with more than one video or audio track are refused | `MediaInput` | `secondVideoTrackIsRefusedWithoutOutput` |
| Matroska tags | Dropped: the native reader ignores them, a fallback intermediate's items pass `MaskedOutput.items`, and the Matroska muxer writes none | `VideoMetadata`, `MaskedOutput.items` | canary Matroska |
| Timed metadata, chapters and their images, Matroska attachments, subtitle and caption tracks (PGS, VobSub), data tracks | Dropped: never written, left out only with consent, never burned in | `requirePreservableStreams`, `Transcoder` | canary Matroska, ActivitySessionTests consent cases |
| Timecode track, its reel name and language | Cannot carry: edits never carry the timecode track | `NativeTimecodePlan` | — |
| Audio | Not covered by masks: masks are visual | — | — |
| Compressed sample copy | Cannot carry: a masked edit always has segments and re-encodes every frame | `VideoEdits.segmented` | canary decodes every frame |
| Frames outside a redaction's time range | Documented limit: the redaction covers only its range | `VideoTimeline` | — |
| Reversed-segment intermediate | Documented limit: an unmasked HEVC copy in the editor's staging, removed on unreverse, close or next launch | `VideoSegmentReverser`, `StagingArea` | — |
| Fallback intermediate of non-native containers | Documented limit: an unmasked copy in staging, removed at the end of the job or editor, or next launch | `StagedMediaFallback` | — |
| Extended attributes: resource fork, Finder info and custom icon, quarantine, `com.apple.metadata` | Dropped when a mask exists | `FileCommitter` (`.usingNewMetadataOnly`) | canary replace |
| Finder comment and tags | Dropped when a mask exists: both hold free text | `FinderAttributes` | canary all paths |
| Creation and modification dates of the file | Kept: not content | `FinderAttributes` | — |
| File permissions and group | Kept on same-name Replace, set on the staged file before the swap; new files get the default mode, as unmasked ones do. Setuid, setgid and sticky bits are never carried to edited content; Undo restores them as far as the system allows the user to set them | `FileCommitter.copyAccess` | `maskedReplaceKeepsTheOriginalsPermissionsAndACL`, `maskedNewFileGetsTheSamePermissionsAsAnUnmaskedOne` |
| ACL | Kept on same-name Replace, set before the swap. The Trash copy for Undo gets the original's group, mode and whole ACL, inherited entries included, before the original is touched | `FileCommitter.copyAccess` | `maskedReplaceKeepsTheOriginalsPermissionsAndACL`, `undoRestoresTheOriginalsGroupModeAndWholeACL` |
| Staging and scratch files | Written only into a staging directory checked before the write to belong to the user with no group, other or ACL allow access, else the item fails; removed when the job ends, stale ones at next launch | `StagingArea.isPrivate`, `ItemContext.requirePrivateStaging` | `privateStagingAllowsOnlyTheOwner`, `maskedStagingRefusesAFolderOthersCanReach`, canary leftover scan |
| History and undo records | Cannot carry: paths, sizes, dates and identities | `HistoryStore` | canary leftover scan |
| Quick Look thumbnails | MacEase writes none; system caches are outside it | — | — |
| Activity comparison previews | Cannot carry: offered only for Compress and Convert | `ActivitySession` | — |
| Original in Replace mode | Documented limit: in the Trash until emptied; Undo restores it | ADR 0007 | canary replace undo |
| Copy Edits | Same save path for each photo | `MediaEditing.photos` | canary two-photo batch |

The canary tests are the oracle. They plant random bytes, a random-noise JPEG,
its Base64 and hex text, and the source's path and file URL in every channel
the platform lets a test write, including a private tag of the photo's colour
profile, an ICC profile on every video frame and a private-use language tag,
read each one back through its own API before saving, and require the oracle
to report each planted channel in the source.
After a save with a solid redaction over the whole frame through every output
path, no output may hold a canary as raw bytes, in a Base64 or hex run decoded
anywhere in the file or in any metadata string, inside any inflated zlib
stream or PNG chunk, as a decodable embedded picture, in any image, thumbnail
or auxiliary image, in any track's samples read to the end with every video
frame decoded, or in extended attributes, Finder tags or leftover staging,
scratch or history files. `MaskedMetadataPropertyTests` adds generated keys in
listed, dropped and unknown namespaces with short, long, binary, structured,
numeric and date values, and requires every surviving field to be listed,
canonical under its validator and within 8 KiB of XMP, 873 bytes of values
and 256 bytes of short text for photos, or once per field across three scopes
and within 338 bytes of item text for videos.

When a mask drops a metadata field, a gain map or a video item, the item warns
once that descriptive metadata, previews, cover art and other embedded data
were not kept.

## Consequences

A masked file is clean of the inventory above, not of everything: the
guarantees of ADR 0101 still stop at decoding, mosaic and blur keep block means
and blurred values, and the original stays in the Trash after Replace. Listed
names can still carry 256 bytes chosen by whoever wrote the original; the
bound, not the content, is what the list guarantees. A masked photo whose
colour profile the system did not make is converted, so it is not
byte-identical with an unmasked save away from its redactions, and colours
beyond Display P3 are clipped. Video HDR is
tone-mapped by the decoder before masking, with the stream's HDR metadata,
which the camera computed from whole frames. The editor's HDR photo preview is
tone-mapped by the unmasked photo's headroom; it is never saved.

Staging isolation rests on the permissions the volume reports. exFAT, FAT
and similar file systems record no owner or mode and report fixed values, so
the staging check passes there and isolation depends on how the volume is
mounted; it is not guaranteed.

Masked saves lose captions, titles, keywords, ratings, labels, creator tool,
copyright and Finder tags that unmasked saves keep, since any of them can
describe or contain what the mask hides. Replace with a mask no longer keeps
the original's extended attributes, including quarantine and download origin.
A masked HDR photo is masked in its HDR encoding before tone mapping, so a blur
or mosaic is computed in that encoding.
