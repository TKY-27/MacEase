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

## Decision

For PDF output, read the package's main part and its relationships with
`XMLParser` from the entries the existing libarchive validation already
reads under its size and entry limits. Collect each body picture's
relationship, its `wp:extent` size and its UTF-16 offset in the paragraph's
run text, modelled on the importer's measured text. Pair source and imported
paragraphs by equal text with a bounded resynchronisation window, verify the
text before the offset and fall back to the end of the paragraph. Decode
with ImageIO, downsample to two pixels per displayed point, fit the text area
and keep JPEG data for opaque photos. A dedicated attachment reserves the
space in layout and the PDF writer draws the `CGImage` itself, because
AppKit's attachment drawing composites in Generic RGB and shifts colours.
Relationship targets must resolve inside the package, external targets are
never fetched, and every picture that cannot be placed is counted in a
`documentImagesOmitted` warning while the conversion succeeds.

## Consequences

DOCX PDFs show their pictures in reading order at Word's size; floating
pictures become inline. TXT output, ODT, RTF and RTFD conversions and DOCX
files without pictures behave as before. Headers, footers, charts and
SmartArt remain absent because AppKit does not import them. EMF and WMF
pictures are counted, not shown. ODT and RTF pictures stay a documented
limit: they need separate parsers for a different package format and for
RTF picture groups. Photo-heavy documents still hit the unchanged 8 MiB
input limit.

Alternatives rejected: filling importer placeholders, which do not exist;
assuming one imported paragraph per `w:p` without checking text, which
misplaces pictures when the importer merges or drops paragraphs; and
launching Word, Pages or LibreOffice.
