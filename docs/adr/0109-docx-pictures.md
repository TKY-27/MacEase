# ADR 0109: Pictures in DOCX to PDF

Date: 2026-12-07
Status: Accepted

## Context

DOCX conversion imports the document with `NSAttributedString` and
`.officeOpenXML`. Issue #26 reported PDFs with text only. On macOS 27.2.1
the importer drops every picture, inline, floating, in tables or VML, and
leaves no attachment, placeholder or attribute where one was
(docs/spikes.md, 2026-12-07). There is nothing to fill in after import.
Exporting through Word or Pages would launch another app, and LibreOffice
would be a new bundled tool outside SPEC sections 22–25.

Real documents hold phone photos of 3–5 MB each, which the 8 MiB input
limit refused after two or three, and they crop, turn and group pictures.
The importer accepts packages whose relationship parts are malformed, carry
trailing junk or a harmless internal entity, or declare the main part
through an unexpected relationship type; reading pictures must not turn
those into failures.

## Decision

For PDF output, read the package's main part and its relationships with
`XMLParser` from the entries the libarchive validation keeps. Collect each
body picture's relationship, its `wp:extent` size, crop, turn and flips and
its UTF-16 offset in the paragraph's run text, modelled on the importer's
measured text. Pair source and imported paragraphs by equal text with a
bounded resynchronisation window, verify the text before the offset and
fall back to the end of the paragraph. Decode with ImageIO, cut the
`a:srcRect` crop from the oriented source, downsample to two pixels per
displayed point (144 ppi) and fit the text area. Opaque JPEG that needs no
crop, EXIF turn or downsampling is embedded as it is; other opaque JPEG and
HEIC are re-encoded as JPEG and the rest as PNG. A dedicated attachment
reserves the turned picture's bounding box in layout and the PDF writer
draws the `CGImage` itself, flipped and then turned about its centre,
because AppKit's attachment drawing composites in Generic RGB and shifts
colours. Word stores the unturned size in `wp:extent` and `a:ext` and the
turn's overhang in `wp:effectExtent`, as layout engines measured against
Word report (no Microsoft document states it); the picture is drawn at
`wp:extent` size. Pictures in a `wpg:wgp` group each take their own
`a:ext`, scaled by the group's extent over its child extent, and follow one
another inline.

All pictures of a document share one decoded-image budget, a quarter of the
frame memory budget, charged at each picture's downsampled size before it
is decoded; references to the same target, size, crop and turn share one
decoded copy. Decoding stops once the pictures alone certainly exceed the
256-page limit, judged by their total area and by stacking pictures wider
than half a line. Pictures beyond either limit are counted as not kept.

Restoring pictures is best effort. On any error other than cancellation,
including unreadable XML, a missing main part, an encoder failure or a page
overflow after layout, the PDF is written from the plain import as before
and every `word/media/` entry is counted as not kept, so the warning stays
true and documents without media show none.

DOCX files may be 64 MiB, and entries under `word/media/` may expand to
96 MiB together beside 32 MiB for all other parts and 1,024 entries.
Validation expands every entry once but keeps only non-media parts; each
picture is read again when placed, through the ZIP central directory and no
larger than its measured size. Other document types keep 8 MiB and 32 MiB.

Relationship targets must resolve inside the package, external targets are
never fetched, and every picture that cannot be placed is counted in a
`documentImagesOmitted` warning while the conversion succeeds.

## Consequences

DOCX PDFs show their pictures in reading order at Word's size, cropped,
turned and flipped; floating pictures become inline. A generated 60 MiB
document of twenty 12-megapixel JPEGs converts in under a second with a
peak resident size of 275 MiB, and one picture referenced 1,024 times is
decoded once (docs/spikes.md). TXT output, ODT, RTF and RTFD conversions and
DOCX files without pictures behave as before. Headers, footers, charts and
SmartArt remain absent and uncounted because AppKit does not import them.
EMF and WMF pictures are counted, not shown. Alt text (`wp:docPr` `descr`)
is not carried and the PDF is untagged. A group's own rotation and its
children's offsets are ignored. A document whose pictures push it past 256
pages despite the lower bound loses all its pictures through the fallback.
ODT and RTF pictures stay a documented limit: they need separate parsers
for a different package format and for RTF picture groups.

Alternatives rejected: filling importer placeholders, which do not exist;
assuming one imported paragraph per `w:p` without checking text, which
misplaces pictures when the importer merges or drops paragraphs; launching
Word, Pages or LibreOffice; reading every media entry into memory, which
would hold up to 96 MiB more for the whole conversion; and baking turns
into the bitmap, which costs a second decode and blank corners.
