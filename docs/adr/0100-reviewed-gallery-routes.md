# ADR 0100: Reviewed gallery routes and download failure reasons

Date: 2026-12-07
Status: Accepted

## Context

Images refused profiles by parsing gallery-dl's `--extractor-info` text and
admitting any single-sounding subcategory minus a short list of account-wide
routes. The text has three columns for instance-based extractors, so a
Mastodon post failed; a Bluesky profile's media tab is named `media` and
passed; a DeviantArt gallery folder is named `folder` and was refused. Gallery
error records and region restrictions all fell into generic messages.

## Decision

A route is the module and subcategory of the extractor class the pinned
gallery-dl's own registry (`extractor.find`) chooses, looked up offline under
the socket guard. Instance values are not used: a direct link's instance
names its subcategory after the host. Only routes in `GalleryDownloader.allowedRoutes`, reviewed
against gallery-dl 1.32.20 as single posts, albums, images, threads, chapters
and gallery folders, pass; every other route is refused before any page is
fetched. A test classifies every registry example and checks each against the table,
and a digest of the
registry's routes fails the test when an update adds, removes or renames one,
until the table is reviewed.

Failure reasons are classified once and shown in English and Japanese.
Gallery-dl `-1` records map by exception class and HTTP status to login,
refusal or rate limit, not found, network failure, private address or an
unreadable gallery; a child-gallery record means the URL is not a single
gallery. yt-dlp region restrictions map to their own reason, and MacEase still
never fakes an origin.

## Consequences

New gallery-dl routes stay refused until reviewed, so a gallery-dl update can
narrow Images until the table is updated. Users see why a gallery or video
failed instead of a request to choose another URL.
