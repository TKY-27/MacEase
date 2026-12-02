# ADR 0089: File operations chosen from JellyKit

Date: 2026-12-03
Status: Accepted

## Context

The owner asked for the needed and popular tools of jellykit.site, a browser
toolkit of 546 tools, and left the selection open. MacEase is right-click-first:
an operation acts on the files selected in Finder, and the top-level menu must
stay short. Most of JellyKit's most used file tools already existed (image and
video editing, conversion and compression, PDF merge, split and compress, JSON
formatting, checksums).

## Decision

Add the tools from JellyKit's Most used and Featured lists that act on files
and were missing, each as an ordinary operation through the section 3.5 commit
sequence, and place every one under More:

- PDFs: Add or Remove Password…, Watermark…, Page Numbers.
- Images: Add Backdrop, Make GIF, Extract Frames.
- Videos: Extract Frames.
- Text: Lines, Compare.
- All files: Base64.

Operations with choices are one entry with presets. Compare needs exactly two
text files and Make GIF two or more images. Extract Frames for images is
offered for GIF, APNG, WebP and HEICS only, not PNG, so it stays out of every
screenshot's menu. Compare writes a unified diff file instead of opening a
window, because Finder Preview already tints diff files.

PDF passwords use the only encryption PDFKit writes, 128-bit RC4, measured
from its output. The panel says so and names Encrypt or Decrypt… for stronger
protection.

## Consequences

Each file kind gains at most three entries under More and none at the top
level. An animated PNG named `.png` is not offered Extract Frames; rename it
to `.apng`. A PDF password does not give modern cryptographic protection.

Alternatives rejected: PDF annotation, signing and form filling, which Preview
already provides; generators and testers that take no file (regular
expressions, QR codes, passwords, UUIDs, colors, invoices), which do not fit a
Finder menu; a compare window; and dropping password addition, since the
disclosure lets the user choose.
