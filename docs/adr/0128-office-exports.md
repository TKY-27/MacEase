# ADR 0128. Offline Office exports

Date: 2027-01-01

Status: Accepted

## Context

Finder already offers PDF and plain text for Word documents. AppKit
cannot render PowerPoint presentations or Excel workbooks. The bundled
SwiftOffice version can render these formats, but may include private
content such as hidden slides.

## Decision

Use the existing document conversion menu and Quick Search. Offer only
formats shared by all selected documents. Export images by page or slide,
CSV and TSV by worksheet, and PDF by document. Keep AppKit for DOCX
to PDF and TXT, including the picture handling from ADR 0109.

Run the pinned SwiftOffice executable offline for the new conversions.
Check the package and give the helper a snapshot in staging. Refuse
documents when hidden material could reach the export. Explain how to
convert a reviewed copy. Validate outputs before the derived-file commit.

## Consequences

Office applications are optional. The bundled executable adds to the
download size. Fonts, layout and calculated values can change. Slide
animations become static. CSV and TSV preserve values only and may prefix
formula-like text with an apostrophe.
