# ADR 0119. Select video sections before download

Date: 2026-12-29
Status: Accepted

## Context

A user may need just the beginning and end of a long video. Remote seeking
would give FFmpeg network access outside the downloader’s URL checks.

## Decision

Collect the desired sections alongside the optional file name before
starting a transfer. Keep the existing downloader and pass only local
files to FFmpeg. Verify the edited video and its soundtrack before saving
one MP4 through FileCommitter. Preserve the original download path when
the user clears the edit or selects the whole video.

## Consequences

Editing requires space and bandwidth for the full source. Re-encoding
allows cuts between keyframes. External captions still refer to the
original timeline, so edited rows exclude them. Apply the existing
omission policy to embedded tracks and chapters.
