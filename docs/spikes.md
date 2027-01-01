# Spikes and Manual Verification

This log records measured macOS framework behavior, memory and latency experiments, and the manual release checklist. When a platform quirk comes up in code review or implementation, add fresh measurements here rather than re-arguing settled findings without new evidence.

**Quick links**

- **Release gate**: [Manual release checklist](#manual-release-checklist) · [Gatekeeper & installer checks](#gatekeeper-and-finder-setup-for-release-400-2026-12-03) · [Hardened Runtime](#hardened-runtime-2026-11-24) · [Apple Silicon hot paths & shared OpenSSL](#apple-silicon-hot-paths-and-shared-openssl-media-tools-2026-12-12)
- **Finder & Preview**: [Finder Sync spike](#finder-sync-spike-2026-10-20) · [Finder Services](#finder-services-and-playback-speed-timing-2026-10-28) · [Docked host panel](#finder-docked-host-panel-2026-11-17) · [Motion sampling](#finder-pane-motion-sampling-2026-12-03) · [Real Finder docking](#docking-against-real-finder-2026-12-03) · [Live Text latency](#finder-preview-live-text-latency-2026-12-07)
- **File safety & archives**: [Exclusive publication on exFAT/FAT32](#2026-11-24-exclusive-publication-on-exfat-and-fat32) · [Low-space HatchZip extraction](#segment-editing-and-low-space-extraction-2026-10-30) · [Selective ZIP reads & SVG](#svg-preparation-and-selective-zip-reads-2026-10-26) · [Base64 padding](#foundation-base64-padding-2026-12-03)
- **Images & editor**: [HDR auxiliary images](#hdr-auxiliary-images-2026-10-21) · [PNG buffer reclamation](#png-work-buffer-reclamation-2026-11-02) · [Join Images memory](#join-images-encoding-memory-2026-12-07) · [PencilKit ink & screen color sampler](#pencilkit-ink-rasterization-and-the-screen-colour-sampler-2026-12-07) · [Redaction stage & chroma](#redaction-stage-decoded-chroma-and-drag-cost-2026-12-07) · [Metal shader cache repeatability](#photo-export-and-the-metal-shader-cache-2026-12-07)
- **Video, audio & downloads**: [Compression and format checks](#compression-and-format-checks-2026-12-31) · [Audio quality and media work](#audio-quality-and-media-work-2026-12-31) · [Native timecode](#native-timecode-output-support-2026-11-24) · [Editor reverse & GOP timing](#editor-reverse-and-overlay-frame-timing-2026-11-24) · [Audio packet copy & HE-AAC / Matroska priming](#audio-copy-and-mp3-gapless-output-2026-11-05) · [Download latency](#media-analysis-and-download-latency-2026-12-03) · [MP4 faststart in-place writes](#2026-12-07--mp4-faststart-writes-in-place)
- **Documents, text & AI runtimes**: [Photo-sized DOCX to PDF](#photo-sized-docx-to-pdf-2026-12-07) · [Word picture import](#word-picture-import-2026-12-07) · [Streaming text & JSON memory](#v100-candidate-verification-2026-10-23) · [TOML ownership](#toml-ownership-2026-10-21) · [ONNX Runtime document provenance](#onnx-runtime-document-availability-2026-11-24)

---

## Reusing preview work (2027-01-01)

Apple M5, macOS 27.2.1, SwiftPM debug engine. An optimized Swift driver
used synthetic local files and a continuous clock. Each timing is the
median of four runs per path in the same build, alternating paths.
The measurements cover individual steps with no UI or file commit.

- **JPEG confirmation.** Preview a 4,000 × 3,000 JPEG (699,277 bytes)
  with a 400,000-byte limit. Run the planner's compression item again
  with and without the preview hint. A fresh search took 193.5 ms and
  eight encodes. Reusing quality and scale took 24.8 ms and one encode.
  All eight outputs were byte-identical at 394,875 bytes. Both paths
  exclude preview generation. A separate 512 × 384 check with a limit
  of two thirds of each input size also produced identical bytes with
  one final encode for JPEG, WebP, HEIC, AVIF and JPEG XL.
- **MP4 size check.** On a 48.17-second 720p HEVC/AAC file, checking
  visible samples against a 12,000,000-byte cap took 0.115 ms. Writing
  and verifying the copy that this check avoids took 149.5 ms. The
  copied video alone occupied 36,939,448 bytes. The required video
  re-encode falls outside both measurements.
- **FLV opening.** Opening a 301.65-second 720p H.264/AAC file
  (103,883,876 bytes) and creating a packet reader took 13.49 ms
  with full inspection and 0.296 ms in preview mode. Both reported
  two tracks and the same duration. This file declared its duration.
  Missing duration still requires a scan. Saving keeps full inspection.

### Reopening previews, FLV readers and MP4 downloads

On the same Mac, a Swift driver linked the debug engine and alternated
paths for five measured pairs after one warm-up pair. The app and package
tests were also running. These medians cover local processing only.

- **Reopening a JPEG comparison.** A 1,800 × 1,200 synthetic JPEG
  (1,172,180 bytes) targeted 234,436 bytes. Preparing the comparison
  took 131.6 ms with a new search and 30.9 ms with the matching hint.
  Both paths encoded the file again. All trials produced the same
  measured output size and decoded comparison pixels.
- **Saving an explicit MP4.** A local transfer fixture supplied a
  20-second 720p H.264/AAC file. The bundled tools took 271.5 ms
  with the movie header at the end and 141.7 ms with it at the
  beginning. The latter kept the file byte for byte. Both outputs
  matched on all 1,539 packet payloads, timestamps, durations and
  flags. The timer included local staging and verification and excluded
  site access and final publication.
- **Reopening an FLV reader.** A 60.14-second H.264/AAC file
  (18,915,443 bytes) took 1.67 ms to open and read the first packet
  with a full scan. Reusing the initial inspection took 0.059 ms.
  This saving applies to subsequent readers of the same input.
  Both readers returned identical tracks and all 4,617 packets.
  Replacing the file at the same path with an identical copy caused
  the reader to reject the old inspection.
- **Audio refinement under disk pressure.** A 32 MiB HFS+ test image
  ran out of room even for a new empty file. Creating an Ogg writer
  returned `ENOSPC`. Passing the real creation failure from each of
  the Vorbis and Opus encoders through the target-size search retained
  the earlier 900-byte candidate and left the original intact.

### Reopening Ogg audio for size searches

On the same Mac, a 180-second stereo Opus file at 48 kHz occupied
4,374,895 bytes. Across eight alternating pairs of runs, the median
time to open the reader and decode the first chunk fell from 2.19 ms
to 0.219 ms when reusing the first inspection. Both readers decoded
all 8,640,000 frames identically. This measures only reader startup.
Each bitrate trial still encodes the audio.

## Audio quality and media work (2026-12-31)

Apple M5, macOS 27.2.1. The review inventoried the Swift sources under
App, FinderSync, MenuCatalog, Engine and Formats and followed the media,
file publication, archive, preview and text-conversion paths. Measurements
below apply to the indicated paths only.

### Audio extraction

Two eight-second 48 kHz stereo MP4s carried the same test signal as
24-bit ALAC and as 256 kbps AAC. Each channel combined different tones
from 421 Hz through 19.2 kHz with low-level seeded noise. Run each
through all eleven `AudioFormat` choices in `VideoAudio.extract`.
Decode the source and result independently with FFmpeg 9.1. Align
priming by cross-correlation, exclude 5,000 frames at each end for the
signal comparison, and check length separately. No gain matching.
The following SNR values use the worse channel of the ALAC input.
This is a stress signal, not a listening test or a codec ranking.

| Output | Previous / new kbps | Previous / new SNR in dB |
| --- | --- | --- |
| MP3 CBR | 192 / 320 | 16.5 / 28.0 |
| AAC in M4A | 192 / 256 | 25.0 / 27.8 |
| Raw AAC | 192 / 256 | 25.2 / 27.9 |
| Ogg Vorbis | 192 / 256 | 25.2 / 26.9 |
| Opus | 128 / 192 | 10.6 / 22.7 |

MP3 energy from 16 to 20 kHz was 3.3 dB below the reference at 192 kbps
and within 0.1 dB at 320. AAC in MP4 copied to M4A unchanged. MP3 from
that AAC grew from 193,580 to 322,604 bytes. Decoded AAC exported to WAV
grew from 1,540,096 to 2,308,096 bytes. Its measured SNR relative to the
decoded source rose from 86.6 to 132.3 dB with 24-bit samples. Raw ADTS
has no equivalent of the MP4 edit list. On this encode it had 2,112
priming frames and 3,072 extra frames in total.

For the 24-bit ALAC source, WAV, AIFF, FLAC, PCM CAF and both ALAC outputs
matched all 384,000 stereo frames. For ALAC, use Apple's `afconvert` to
decode to Float32 WAV. FFmpeg 9.0.3 and 9.1 with default trimming returned
1,024 fewer frames on these M4A and CAF outputs. The last compressed packet
already contained 3,072 of a nominal 4,096 samples. With
`-flags2 +skip_manual` the full count was present. Keep the Apple timing
information and track this as a player compatibility issue.

### MP3 duration on macOS

At 44.1 kHz and 320 kbps, a 0.75-second trim contains 33,075 frames.
With the Info marker, AVAudioFile reported 34,227 frames, returned
33,984 and then raised OSStatus −39. Changing the read size did not
help. With the Xing marker and a recomputed LAME tag CRC, the same
audio packets decoded to 33,075 frames. The encoded bitrate stayed
constant. Some tools may infer a variable rate from the marker alone.

The comparison covered mono and stereo at 44.1 and 48 kHz, all eight
CBR rates and seven input lengths (1,152, 1,153, 33,075, 36,000,
88,200, 96,000 and 957,440 frames). With Info, 38 of 224 AVAudioFile
reads gave a wrong length, including 14 read failures. With Xing,
AVAudioFile and the bundled FFmpeg both returned the expected frame
counts in all 224 cases. This supersedes the earlier observation
about the extra tail frame for local MP3 encoding.

### Loudness and channel layout

For each layout from mono through 7.1, drive one channel at a time with
a 1 kHz sine at −20 dBFS for two seconds at 48 kHz. Compare the local
integrated loudness against the bundled FFmpeg `ebur128` filter, with
the layout specified explicitly. The previous meter disagreed on 11
of 36 channels. It underweighted the rear channels in quad, 6.1 and 7.1
by 1.5 LU and included the LFE channel in 6.1 and 7.1. All 36 now
agree within 0.1 LU or fall below the absolute gate. LFE still counts
for peak protection.

The four final samples −0.5, −0.5, 0.5, 0.5 measured −6.02 dBTP
when the file ended immediately and −3.55 dBTP with trailing silence.
Flush the interpolation filter into silence when reading the peak.
The independent double-precision test now includes the entire tail.
Only Normalize Loudness uses this meter.

### Repeated work

- One controlled shared playlist with three selected entries used five
  yt-dlp launches including initial analysis, down from seven. One
  counted ffprobe call per unchanged file replaces a header read followed
  by a second process to count packets. The fixture checks all IDs after
  reordering. These are process counts. Live provider and network latency
  were outside the experiment.
- For a 13-second 1280 × 720 30 fps HEVC/AAC MP4 and a 4,000,000-byte
  target, `VideoCompressor.run` in a SwiftPM debug build took 3.57, 3.67,
  3.14 and 3.02 seconds before the changes. A run with only the copy
  search change took 3.97, 3.27, 3.79 and 4.26 seconds. After the packet
  queue and scheduling changes, times were 2.28, 2.02, 1.90 and 1.92
  seconds. The last run group used one remux and two video encodes with
  no audio-only attempts. All results were between 3.82 and 3.83 MB.
  These sequential observations under changing load exclude final file
  publication. The timings cannot isolate individual changes.
- A directly supported Vorbis rate now requires one encoder capability
  query instead of trying all 57 rates. The complete range is still
  checked for custom sizes and unsupported rates.

- For one minute of 48 kHz stereo AAC in M4A, the local packet count,
  remux and two decode checks took a median of 91.5 ms. Keeping the
  downloaded file and running its packet count and full decode took
  44.6 ms. Six runs per path alternated order with the bundled tools.
  The decoded PCM matched. These timings exclude network, UI and
  publication. An independent loopback test checks byte identity for
  M4A with AAC or ALAC, MP3, PCM WAV and FLAC.
- For a 13-second 1280 × 720 WMV2 and 24-bit PCM Matroska file with
  aligned starts, four alternating pairs of bundled FFmpeg conversions
  took 0.998–1.012 seconds to create a 15,681,679-byte HEVC/PCM MOV
  versus 0.013–0.017 seconds for a 3,742,459-byte audio-only PCM MOV.
  Both staged tracks start at zero, last 12.992 seconds, and decode to
  the same 3,741,696 bytes of PCM as the source. These times cover
  intermediate creation only. The export still probes the files, checks
  the stream properties and encodes and verifies the requested output.

### GIF encoding and concurrent writes

ThreadSanitizer reported concurrent modifying accesses to the Swift
array holding encoded frames. A mutex now protects each completed
frame assignment. Palette mapping and compression stay parallel.
With the same 96 one-pixel frames and per-frame palettes, ten encodes
and ImageIO reads preserved every color in sequence without a report.

In a separate Swift 6 optimized build, five runs each on the in-memory
320 × 180 test gradient (30 frames at 15 fps) took a median 17.4 ms
for MacEase and 21.4 ms for ImageIO. The files contained 30 frames
and measured 166,114 and 182,696 bytes respectively. Both started
with RGBA buffers. The ImageIO time includes creating CGImages.
These figures cover this pattern only. The package tests separately
check structural similarity, transparency and timing.

### Implementation review

| Area | Finding and follow-up |
| --- | --- |
| Video containers and conversion | AVFoundation and VideoToolbox handle native formats. Swift reads AVI, FLV and Matroska/WebM. Fallback extraction now avoids video encoding for aligned tracks. For other cases compare timing, selected tracks, layout and cancellation before changing the demuxers. Matroska HE-AAC limitations remain in SPEC §8.3. |
| GIF, PNG and SVG | Keep local GIF palette selection and LZW given the comparison above. See the icon comparison below for edge fidelity and file size. PNG already uses libdeflate plus local palette and fidelity checks. Preserve the color and memory limits from ADR 0049. |
| Audio | AAC and ALAC use Apple codecs. MP3 uses FFmpeg/LAME. FLAC, Opus and Vorbis use upstream libraries. Keep the Accelerate meter with the verified channel weights and end-of-file peak check above. |
| Download | The selector and receipt checks enforce page, language and format choices. The Downloads signposts distinguish analysis, transfer, remux, merge, conversion and verification. One FFmpeg invocation that both merges and converts has a single interval. Keep media URLs and cookies out of persistent caches. |
| File and archive handling | FileCommitter and Undo enforce replacement and recovery rules. The archive paths already use libarchive and HatchZip. Keep path checks, filename decoding and durable progress. Related Files hashes the source twice to detect mid-scan changes. |
| Finder and structured text | Preview and storage share selection URLs. A separate reader measures file sizes. JSON keeps number tokens verbatim. Markdown, YAML and TOML already use external parsers. Preserve exact numeric round trips when comparing alternatives. |

## Compression and format checks (2026-12-31)

Local synthetic files, SwiftPM debug libraries, successive runs under
varying machine load. The baseline used the existing development build.
The comparisons exclude Finder, network, UI and final publication.

- Loop the video of a 10-second 320 × 180 H.264 file to make a 10-minute
  MKV. Sample six 320-pixel frames at 0.25, 0.75, …, 2.75 seconds.
  With a full index, the three runs took 366, 259 and 264 ms. Sequential
  sampling on the open input took 172, 59 and 60 ms. A follow-up run
  after the bitrate adjustment took 139, 60 and 60 ms. The regression
  fixture compares all six frames pixel by pixel with the indexed path.
  A container lacking duration metadata may still need a duration scan
  when opened.
- A 13-second WMV2 MKV already fit a 10 MB target. All three baseline
  checks created an intermediate file (295–343 ms). All three updated
  checks skipped conversion (0.4–10.4 ms).
- Compress a 10-second H.264/AAC MP4 to at most 1,100,000 bytes. Both
  new outputs were 1,039,263 bytes. FFmpeg stream-copy hashes of the AAC
  payload matched the source. The previous output re-encoded the audio.
- For 0.3 seconds of stereo Opus at 48 kHz, a 10,000-byte limit on a
  13,861-byte input took nine encoding passes, down from 33 in the
  initial investigation. The result was 9,977
  bytes and decoded to all 14,400 frames. The rate search can miss a
  higher fitting rate when encoded sizes vary non-monotonically.
- Remux the 250 video packets into MKV, FLV and AVI. The bundled ffprobe
  and Swift readers now agree on packet count and ten-second duration.
  AVI declared 6,000 slots of 78 µs in the main header and a stream clock
  of 1/600 second. Only every 24th slot carried a frame. The old reader
  reported 0.468 seconds. The corrected timestamps end at 9.96 seconds.
  Median time to open and count the video packets in five runs was
  0.41 ms for MKV, 0.88 ms for FLV and 1.77 ms for AVI in the Swift
  process. Running the bundled ffprobe with `-count_packets` took
  12.47, 10.12 and 9.89 ms respectively, including startup and JSON
  output. This measures the cost of the two integration paths on short
  files. It cannot isolate parser speed. Retain the existing readers
  and test sparse timing independently.

Compare the single-color SVG tracer with VTracer 1.1.0 in black-and-white
mode with speckle filtering disabled. Render four 256 × 256 masks on white
with resvg-py 0.6.0, threshold at 128 and count pixels differing from the
input. Times are median milliseconds for tracing and SVG generation over
five warm runs, including the Python binding for VTracer.

| Mask | MacEase errors | VTracer errors | MacEase ms | VTracer ms |
| --- | ---: | ---: | ---: | ---: |
| Ring | 152 | 401 | 0.451 | 2.109 |
| Stairs | 7 | 0 | 0.305 | 1.982 |
| Bars | 7 | 0 | 0.421 | 1.704 |
| Ellipse with two holes | 160 | 234 | 0.378 | 1.981 |

VTracer wrote smaller files in every case and reproduced straight edges
more accurately. The local tracer was faster and changed fewer pixels on
both curved shapes. Keep it for now. The experiment covers only these
four monochrome masks. The comparison tools are outside the product.

## Metal archive usage in the app test host (2026-12-31)

The unified log attributed `MDB_MAP_FULL` in `MacEase Tests` to Apple's
Metal framework. The process had the following LMDB environment open
under the current user's Darwin cache directory (`getconf DARWIN_USER_CACHE_DIR`).

```text
io.github.tky27.MacEase.tests/com.apple.metal/archiveUsage.db/
```

Four image compression, video and editor tests reproduced 258 warnings
with a 1,032,192-byte `data.mdb`. After closing the test host and moving
only that environment aside, the same four tests passed on the same
build with zero warnings. Metal regenerated a 245,760-byte data file.
The limit concerns the database map. The volume had free space.

Two full runs increased the file to 507,904 and then 786,432 bytes.
Regeneration alone leaves little headroom. A unique
`TEST_RUNNER_DIRHELPER_USER_DIR_SUFFIX` isolated the cache but also
changed the temporary directory. On macOS 27.2.1 the static WebKit
preview test then loaded an image above its permitted directory.
The failure repeated in isolation and cleared with the normal environment.
Keep the original fixture and its zero-width assertion.

Before host tests, `scripts/prepare-test-metal-cache.py` checks this one
environment at 512 KiB or above. It skips a running test host, open files,
links, unexpected contents and inconclusive process checks. Both usage
files move out together for disposal. The original test environment stays
in use. No shader libraries, app settings or production caches change.
The full run with this preflight passed all 810 app tests, including the
WebKit check. The final data file was 475,136 bytes with zero map warnings.

For a recurrence outside Make, verify the sender in the unified log and
the database with `lsof`. After closing the test host run
`python3 scripts/prepare-test-metal-cache.py` and repeat the tests.
MacEase never performs this cleanup at launch.

## Matroska AAC-LC preroll (2026-12-14)

The [macOS 26 conversion](https://github.com/TKY-27/MacEase/actions/runs/49173785337)
read 96 packets after copying 95 from Matroska. The first packet appeared
twice. The macOS 27.2.1 reader returned 95 packets but reported an edit
starting at 2,112 frames and a duration of 94,848 frames at 48 kHz.

The [two-packet comparison](https://github.com/TKY-27/MacEase/actions/runs/49181912059)
used the same first two AAC packets and edit with and without a roll
recovery group. Only the version with the group preserved all 95 packets,
a 1,024-frame edit and 96,000 audible frames across MP4, MOV and M4V on
both systems. The macOS 27 engine test also compared all stereo samples
from the bundled FFmpeg decoder against the source. The samples matched
exactly. The SDK's public decoder refresh count was 1 in both variants.

## SVG dimensions in WebKit (2026-12-14)

The preview fits a 40 × 20 SVG inside a 368 × 268 image box. On
[macOS 26](https://github.com/TKY-27/MacEase/actions/runs/49180826619),
WebKit reported 368 × 184 for `naturalWidth` and `naturalHeight`.
On macOS 27 it reported 40 × 20. With both CSS dimensions set to
`auto`, both returned 40 × 20. The test checks the fitted image in the
production layout before measuring its intrinsic size in the same page.

## AAC onset in native containers (2026-12-14)

On macOS 27.2.1, FFmpeg decoded the first audible sample 2,112 frames
late and returned 2,240 extra frames at 48 kHz for MP4, MOV and M4V.
The test copied the video from `ffmpeg-h264-aac.mp4` and encoded stereo
AAC at 128 kbps. With the final asset writer encoding AAC, all three
outputs met the 10 ms onset and sub-packet length bounds. For the
separate late-audio, late-video and both-late fixtures, AVFoundation
measured one sample of error at both markers.

## Media and disk images on macOS 26 (2026-12-14)

On macOS 26.7.3 (25G342) with Xcode 26.6, the same Core Image JPEG
exposed two 420f gain-map descriptions. The ISO entry used Apple’s
HDRToneMap namespace and the second entry used Adobe’s hdr-gain-map
namespace. macOS 27.2.1 returned only the ISO entry. With both calibrations
retained, [12 JPEG and HEIC round trips](https://github.com/TKY-27/MacEase/actions/runs/49162000776)
passed pixel and calibration verification on macOS 26. Use these results
only for the synthetic fixtures.

[ImageIO on macOS 26](https://github.com/TKY-27/MacEase/actions/runs/49161225344)
kept the private test bytes on disk but returned a standard sRGB or P3
profile for HEIC and gain-map JPEG. Adobe RGB exposed the original
profile, revealing a masked export that failed SDR verification on the M5.
Converting the masked base into the SDR output space fixed both formats.
The MP4 writer exposed four ISO fields and omitted the six iTunes items.
Its M4V writer declares mp42 compatibility. Promoting that brand in the
test file retained all six values, the language tag and the ICC payload.

The same runner mounted temporary exFAT and FAT32 images as UID
4294967195 with owners enabled. Both returned EACCES on file creation.
With owners disabled both mounted as the invoking UID 501 and accepted
writes. APFS still uses real ownership for the ACL tests.

## Hosted app checks (2026-12-14)

In [CI run 49131700926](https://github.com/TKY-27/MacEase/actions/runs/49131700926)
Vision reported no Neural Engine backend and threw `nilError` when reading
the download panel. Request CPU recognition where supported and run the
same request on a known word first. Keep checking the actual rendered
notice for MP4, WebM and Original Format. The device gate rejects skips.

The photo inspector lost its visibility preference after returning from
Markup. A constant binding while Markup was active blocked dismissals
from that tool, but the [hosted check failed again](https://github.com/TKY-27/MacEase/actions/runs/49196034634).
On macOS 27.2.1, delivering a dismissal through the binding captured
*before* entering Markup reproduced the failure after returning to Adjust.
Entering photo Markup now invalidates that binding. The regression test
also verifies that the restored inspector still accepts user changes.

On [macOS 26.7.3](https://github.com/TKY-27/MacEase/actions/runs/49226728122)
the save cancellation button was enabled and hit-tested correctly, but
all three clicks delivered immediately after ordering the window were
lost. Forcing display or making the window key gave the same result.
Clicks after 20 or 100 ms succeeded in all six trials. On 27.2.1 all 21
trials succeeded. Allow 100 ms for initial display in this one test.
Queue mouse-up before sending mouse-down so synchronous tracking can
complete. Keep the actual click and the original ten-second deadline.

## Video color and ProRes fallback (2026-12-14)

In [CI run 49131700926](https://github.com/TKY-27/MacEase/actions/runs/49131700926),
the six frames in the late-GOP reversal had mean RGB errors of 11.53–12.30.
On M5 with macOS 27.2.1, the decoder supplied BT.601 and SMPTE C while the
encoder wrote BT.709. On this machine, the original errors were 7.49–8.14.
Decoding to RGB first gave 0.90–0.97, while preserving the native matrix
and primaries gave 0.14–0.25 and kept native buffers.

The hosted PQ tests returned 253 or 254 for the brightest bar. On M5 the
platform reference also reached 254. Direct NV12 tone mapping failed the
neutrality bound on HLG. Retain BGRA and apply a smooth shoulder, leaving
the first 205 levels unchanged. The 256-level ramp and both PQ and HLG
fixtures passed with the original error, neutrality and temporal limits.

With ProRes hardware denied in a test wrapper, five fallback tests reproduced
all eight corresponding CI failures. With software ProRes forced, all five
passed, including VP9 transparency and 129×127 output. Allowing software
without forcing it gave identical decoded hashes to hardware-only for
10-frame 128×128 BGRA, P410 and P210 clips on M5.

## Image orientation and font selection on Xcode 26 (2026-12-14)

In [CI run 49131700926](https://github.com/TKY-27/MacEase/actions/runs/49131700926),
Xcode 26.6 accepted EXIF orientation 9 as a CGImagePropertyOrientation.
The gain-map transform then trapped on the unknown case. Xcode 27.2
rejected the same raw value. Check the EXIF range 1 through 8 at the
conversion boundary on both SDKs.

Swift 6.3.3 also aborted during IR generation for the font picker in
both Debug and DebugTests. The failing thunk converted an actor-isolated
Int setter. An explicit closure lets the binding supply the isolation.

## Playlist metadata and HE-AAC output length (2026-12-14)

On an M5 with macOS 27.2.1, the metadata projection from `b9c8c651` took
a median 524 ms (474–569 ms) for 512 synthetic entries with 24 formats each.
Copying the approved fields directly took 32.7 ms (25.5–41.7 ms). Ten paired
runs alternated order using the same bundled yt-dlp 2026.12.12. All decoded
JSON results matched, at 1,453,236 bytes per document. The measurement
includes JSON encoding and decoding and excludes extraction and network time.

For four MP4 links on a loopback fixture with a 150 ms response delay,
five pairs of analyses using the same downloader took a median 2.106 s
one link at a time and 1.112 s with two analysis slots. All IDs and input
positions matched. A separate analysis while two downloads ran reached four
simultaneous requests. Both saved files matched the 1,171,930-byte fixture.
The test-only loopback wrapper leaves the public URL policy unchanged.

For the two-second HE-AAC v2 fixture, AVAssetReader emitted 962 extra
silent frames in 11 of 200 reads and 822 in four more. HE-AAC v1 produced
962 extra frames once in 200 reads. AAC-LC had no overruns in 200 reads.
Clipping HE-AAC at the edited track or selection end gave exactly 88,200
frames for each full read and 44,100 for each 0.5–1.5 s selection across
200 reads per range and variant. Full-track PCM differed from AVAudioFile
by at most 9.24 × 10⁻⁷ in absolute amplitude.

## Finder preview area and photo adjustments (2026-12-13)

On macOS 27.2.1, Finder exposed a standard window identified as `FinderWindow`,
a direct `AXSplitGroup` and an `AXScrollArea` named `previewPaneScrollView`
with **View > Show Preview** enabled in icon, list and gallery views. Column view
used an `AXBrowser`. This observation establishes the lookup path, not real-world
drag latency or compatibility with macOS 26.

On an M5, seven paired exposure updates of a 960 px preview with 24 translucent
300-point strokes took a median 1,192 ms without layer reuse and 5.01 ms with
a warm layer. All seven pixel hashes matched. Parallel builds were running.
This measures repeated adjustments with expensive annotations, not initial
rendering, unannotated photos or export.

## Apple Silicon hot paths and shared OpenSSL media-tools (2026-12-12)

Measured on an Apple M5 (Release build, [ADR 0111](adr/0111-copy-path-unification-and-apple-silicon-hot-paths.md)):

| Benchmark / workload | Before | After | Speedup | Key technique |
| --- | ---: | ---: | ---: | --- |
| `text.lines.shortRecords` (100,000 lines) | 0.1471 s | 0.0108 s | 13.7× | Zero-alloc byte-level UTF-8 validation & raw-UTF8 fast path |
| `formats.svg.trace8` (512×512) | 0.0382 s | 0.0047 s | 8.1× | Flat `[Int32]` Marching Squares, parallel layers, hoisted Douglas–Peucker, zero-concat `CurveFitter` |
| `folder.analysis` (1,000 files + 100 empty) | 0.1650 s | 0.0289 s | 5.7× | POSIX `opendir`/`readdir`/`fstatat` walker & `lstat` identity |
| `formats.pixelBuffer.isOpaque` (20× 3 MP) | 0.0230 s | 0.0042 s | 5.5× | `SIMD4<UInt32>` alpha scanning & `vImage`/`memcpy` paths |
| `Parse 5000 paths` | 0.0170 s | 0.0040 s | 4.25× | Zero-alloc UTF-8 `RequestPath` validation & single-pass `RunRequest` |
| `Menu for 1000 items` | 0.0160 s | 0.0040 s | 4.0× | Single-pass UTF-8 `FileKind.classify` |
| `services.applicableEntries` (249×1,000) | 0.00168 s | 0.00044 s | 3.8× | Single-pass UTF-8 classification & selection summary |
| `text.convert.batchEligibility` (1,000 rejected) | 0.2141 s | 0.0639 s | 3.35× | Single-`stat` POSIX `ContentSniffer` |
| `engine.progress.largeBatch` (204,000 events) | 0.1445 s | 0.0508 s | 2.85× | O(1) `LaneGate` queue, `firstUnfinished` cursor, single `Date()` per snapshot |
| `formats.png.quantize256` (0.8 MP alpha) | 0.5654 s | 0.2105 s | 2.69× | `SIMD4` fast Oklab `cbrt`, zero-alloc Wu splitter, parallel Hamerly k-means, flat KD-tree parallel `PaletteMapper`, parallel dual-strategy `libdeflate` |
| `formats.gif.encode` (12× 640×480) | 0.0822 s | 0.0392 s | 2.10× | Parallel multi-frame encoding, fused diff/mask/bounds, zero-copy quantizer sampling, packed 16K LZW table |
| `folder.duplicateSamples` (50× 4 MB / 1,000× 128 B) | 7.06 ms / 24.0 ms | 3.83 ms / 13.1 ms | 1.85× / 1.83× | Single-fd POSIX `pread` |
| `formats.loudness` (60 s 48 kHz stereo) | 0.0260 s | 0.0168 s | 1.55× | Float `vDSP_conv` true peak & parallel per-channel BS.1770-4 metering |
| `12 MP HEIC to JPEG` | 0.1170 s | 0.0780 s | 1.50× | Shared `CIContext` & `vImage` RGBA→RGB |

Rebuilding `media-tools` with shared OpenSSL 3.5.10 (`libcrypto.3.dylib` /
`libssl.3.dylib`), disabled unused CPython C extensions, and pruned unused
standard-library packages reduced `lib-dynload` from **14.1 MB to 5.1 MB**
(−63.6%), `lib/python3.14` from **52.7 MB to 41.6 MB** (−21.0%), and total
`media-tools` from **83.5 MB to 77.7 MB** (−5.66 MiB net), with all 63 Mach-O
signatures and QuickJS isolation checks passing.

## Photo-sized DOCX to PDF (2026-12-07)

On an Apple M5 running macOS 27.2.1 (26B131), a debug build converted a
generated 59.8 MiB DOCX holding twenty 4032 × 3024 noise JPEGs of 3.18 MB
each, one per page at 468 × 351 pt, in 0.82 s; the process's peak resident
size rose from 68 MiB to 275 MiB. A 3.4 MiB DOCX with one 3.6 MB
1200 × 1000 noise PNG referenced 1,024 times at 400 × 300 pt converted in
0.49 s with a peak of 101 MiB: one decode, 512 pictures on 256 pages and
512 counted as not kept. Before the shared budget and cache the same kind
of document peaked at 2,496 MB in 75 s and failed on the page limit.

## Word picture import (2026-12-07)

On an Apple M5 running macOS 27.2.1 (26B131), `NSAttributedString` with
`.officeOpenXML` imported hand-built DOCX packages without any picture. Inline
`wp:inline`, floating `wp:anchor`, table-cell and legacy VML `v:imagedata`
pictures all vanished and left no attachment character, placeholder or
attribute. Headers and footers were not imported at all, text included. The
surrounding text survived unchanged, one imported paragraph per body `w:p`,
including table-cell paragraphs and image-only paragraphs, which became empty
lines. `w:tab` became U+0009, `w:br` U+2028, a page break U+000C; `w:cr`,
`w:noBreakHyphen`, `w:softHyphen`, `w:sym`, footnote references,
`w:delText` and `w:instrText` produced nothing; text-box paragraphs joined
their anchoring paragraph. Without `_rels/.rels` the importer still read
`word/document.xml`. `.openDocument` dropped ODT `draw:image` frames
and `.rtf` dropped `\pict` PNG blips the same way.

AppKit draws an `NSTextAttachment` image into a PDF context inside a
transparency group whose blending space is Generic RGB, so sRGB colours
shift: 230/20/20 rendered as 230/33/21 and 220/0/220 as 219/54/220. Drawing
the `CGImage` straight into the page context kept 230/26/26 exact. A JPEG
`CGImage` from ImageIO entered the PDF as DCTDecode without recompression.

A generated 50-page DOCX with 100 distinct 4000 × 3000 JPEG gradients
(2.1 MB package, 20.8 MB expanded) converted to PDF in 0.06 s and 26 MB
above the starting footprint without pictures (11 pages, 28 KB), and in
0.70 s and 44 MB with them (50 pages, 2.0 MB), each picture downsampled to
two pixels per displayed point. Two 12-megapixel noise JPEGs took 33 ms each.
Camera photos of 3–5 MB each exceed the unchanged 8 MiB DOCX input limit
after two or three pictures.

## Join Images encoding memory (2026-12-07)

On an Apple M5 running macOS 27.2.1 (26B131), the Release `Benchmarks image.join`
job joined ten 4000 × 3000 and ten 3000 × 4000 HEIC files into a 3000 × 62500
JPEG. With a bitmap-context snapshot, peak RSS rose from 930 MB after drawing
to 1583 MB during ImageIO encoding. Giving ImageIO a data provider backed by
the finished canvas kept peak RSS at 930,021,376 and 930,152,448 bytes
on two runs. The jobs took 1.806 and 1.372 seconds, including output verification
and commit. Input generation was outside the timed interval.

## Foundation Base64 padding (2026-12-03)

On macOS 27.2.1 (26B131), Darwin Foundation's `Data(base64Encoded:)`
returned 1, 2 and 1 bytes for `====`, `AA=A` and `AA======`, respectively.
The Base64 file operation checks the padding suffix across read boundaries
before passing complete quanta to Foundation.

## Gatekeeper and Finder setup for release 4.0.0 (2026-12-03)

On macOS 27.2.1 (26B131), the GitHub DMG matched the published SHA-256
`3b22fa2d54145fc63b52b810c1227114b37832cc1c5c7a93b4cbaba55f599c80`.
Its leaf certificate's SHA-256 matched the local release certificate. With
assessments enabled and a synthetic Safari quarantine attribute on the DMG:

| Check | Observation |
| --- | --- |
| DMG | Strict signature valid. `spctl -a -t open --context context:primary-signature -vv` rejected it. A read-only, non-browsing attach succeeded. In a separate macOS 27.2 test, the orchestrator opened a quarantined copy of the 4.0.0 DMG with `open`; it mounted without a System Settings visit. |
| App | Strict deep signature valid. `spctl -a -vv` rejected the copied app. `syspolicy_check distribution` reported a missing notarization ticket. |
| Embedded code | All 73 Mach-O signatures, runtime flags and entitlement sets passed the release verifier. The host seals the appex by code requirement and the sampled executables and dylib by SHA-256. The copied appex, age, FFmpeg and libavcodec retained quarantine and each failed standalone execution assessment. |
| Finder entry points | The release Info.plist declares the MacEase file service. The 4.0.0 host registers it at launch. Welcome opens Finder extension settings only from Turn On and Full Disk Access only from its separate button. Preview starts with a nonprompting Accessibility check. |

Apple describes the host's first-launch decision as covering bundled code.
Assessing each file individually cannot establish a second helper dialog.
The available syspolicyd and tccd records did not identify what opened
Privacy & Security on the owner's second visit. No release code was launched
or extension enabled during this check. The clean-account app launch and
subsequent Finder menu interaction remain unmeasured.
[Apple DTS on bundled tools](https://developer.apple.com/forums/thread/706379)
and [disk image assessment](https://developer.apple.com/forums/thread/741219).

GitHub returned `immutable: false` for v4.0.0 and listed the DMG, the media
sources archive and their checksums. A locally stamped 4.0.0 installer fetched
the exact versioned DMG over HTTPS and staged it in a private directory. The
installed app reported 4.0.0, passed strict deep verification and retained
quarantine. An ad-hoc detached installer signature passed byte verification
but failed the publisher requirement. Changed script bytes failed detached
verification. No production installer signature or clean GUI launch was tested.

## Native timecode output support (2026-11-24)

Measured on macOS 27.2.1 (26B131), Xcode 27.2 (27B52), macOS 27.2 SDK.
A native 30 fps `tmcd` format description from a 24 fps MOV was supplied to
`AVAssetWriterInput(mediaType: .timecode, outputSettings: nil, sourceFormatHint:)`.
`AVAssetWriter.canAdd(_:)` returned:

| Writer file type | Accepted timecode |
| --- | --- |
| `.mov` | Yes |
| `.mp4` | No |
| `.m4v` | No |
| `.m4a` | No |

MOV accepts timecode samples in the same writer session and supports source
video/timecode associations. The reader also emits zero-sample marker buffers,
including leading controls, invalid timestamps and a rounded trailing end marker.
Never append those markers: they can stretch the preceding sample.

A generated 24 fps, 10-frame FFmpeg MOV has movie timescale 1000, track range
417/1000, and a real timecode sample of 5120/12288 (exactly 10/24). Appending its
trailing marker changed that sample duration to 5124/12288. Skipping markers
alone with writer movieTimeScale 1000 produced track duration 416/1000. Using
the exact least common multiple of the source movie and timecode media scales
(1536000 here) retained 5120/12288 and its exact presentation end. The 30 fps,
31-frame case also passes through compression and MOV recipes.

Verification requires identical timecode payload, sample count, format
(including frame duration, quanta and flags), PTS/DTS, sample duration, output
PTS/duration, association membership, enabled state, language and metadata.
Track start must match exactly. Only track duration may differ by strictly less
than one source movie tick, `CMTime(value: 1, timescale: sourceMovieScale)`,
because source movie-level durations already contain rounding. A test rejects
a difference equal to that bound. The output writer uses the exact common
scale; scale overflow/rounding is rejected before encoding.

Every material sample is checked before encoding against its own format and
each declared sample size (four-byte tmcd or eight-byte tc64). Empty tracks,
multiple format descriptions, multiple nonempty edit segments and clipped sample
durations require prior omission consent. Starting an `AVAssetReader` on a
zero-sample track (`totalSampleDataLength == 0` / nil decode-order sample
cursor) races CoreMedia's background reader pipeline: `startReading()` succeeds,
and `copyNextSampleBuffer()` returns `nil` with `.completed` if called within
tens of microseconds but fails with `AVFoundationErrorDomain -11800` /
`NSOSStatusErrorDomain -12842` once the background pipeline runs (measured on
macOS 27.2.1: 1/20 at 0 us, 11/20 at 100 us, 20/20 at 20 ms across timecode,
subtitle, metadata, audio and video tracks). `NativeTimecode.materialSamples`
therefore checks `totalSampleDataLength > 0` and sample-cursor presence before
constructing `AssetTrackReader`. A direct native replay of two samples
trimmed from 0.5 to 1.5 seconds changed the final raw duration from 1 to 0.5 s;
a single clipped sample also shortened the visible range from 1 to 0.5 s.
Removing markers and using an exact movie scale did not reproduce those edits.
These cases ask before encoding rather than weakening sample verification.
Valid tc64 above Int32.max, negative/discontinuous values, two timecode tracks,
23.976, 29.97/59.94 drop-frame, 25/50/60 fps, HDR-to-SDR and subtitle-only
omission are covered by native regression tests.

MP4, M4V and M4A require explicit omission consent before encoding. Regenerating
from a timecode string changes the rate when it differs from the video rate.
Do not post-remux AVAssetWriter output: packet hashes alone missed HEVC alpha
sample-description corruption and removal of leading empty edits.

Apple's API contract: [Timecode support](https://developer.apple.com/library/archive/technotes/tn2310/_index.html),
[pass-through output settings](https://developer.apple.com/documentation/avfoundation/avassetwriterinput/outputsettings).

## ONNX Runtime document availability (2026-11-24)

An empty worktree-local `Vendor/src/ai-audio` cache reproduced the failure in
`scripts/build-ai-audio.sh`: the first four assets downloaded successfully,
then the ONNX Runtime v1.28.2 raw LICENSE URL returned HTTP 404. The raw
ThirdPartyNotices URL, repository page, repository API, v1.28.2 source page
and official codeload source archive also returned 404. No cause is established.

The ordinary `onnxruntime` PyPI version JSON and official
`Microsoft.ML.OnnxRuntime` NuGet package URL for 1.28.2 returned 404; their
version indexes contain 1.28.0 but not 1.28.2. The Managed NuGet variant also
returned 404 for 1.28.2. No replacement runtime version was adopted.

The official `onnxruntime-windowsml` PyPI release 1.28.2.202609030142 is available
and lists wheels only, with no source distribution. Its CPython 3.11 Windows
arm64 wheel is 26,167,729 bytes, SHA-256
`95f4b53dd284052ff8b5a869d86cbc511342bec8e727249e4f3fcaece0dd99a8`.
The wheel supplies only text documents to the macOS build; it is not installed.

| Wheel member | Raw bytes | Raw SHA-256 | CRLF pairs |
| --- | ---: | --- | ---: |
| `onnxruntime/LICENSE` | 1,094 | `c250d6278f0b47a6439fb7592b08b58a55eb9f535aa49a1db63211c3f982b674` | 21 |
| `onnxruntime/ThirdPartyNotices.txt` | 331,175 | `fb0af774b4d7cffc5b9d046f2aaeade2f37df2f80abf8033c95dfffcc77a8866` | 6,121 |

Replacing every CR LF with LF produces exactly 1,073 and 325,054 bytes,
respectively. Both normalized hashes equal the unchanged document pins in
`Vendor/ai-audio.lock`, and the bytes equal the installed MacEase app's copies.
Only line endings differ. The lock and build check the artifact, raw members
and normalized documents separately. The unavailable source is recorded as
unavailable, not replaced by a binary package; see `docs/ai-audio.md`.

Availability audit used HEAD requests with redirects, without downloading large
archives. Counts below describe the original lock entries before this fix.

| URL class | HTTP 200 | HTTP 404 | Scope |
| --- | ---: | ---: | --- |
| AI-audio inputs | 22 | 2 | All 24 asset URLs; only ONNX Runtime documents failed |
| Native dependencies | 24 | 0 | Every URL in `Vendor/deps.lock` |
| Media tools | 17 | 0 | Every URL in `Vendor/media-tools.lock` |
| Upscaler model and license | 5 | 0 | Four revision-pinned Hugging Face artifacts and Apache license |

The other AI-audio inputs include three Python wheels; sherpa, GTCRN, Spleeter,
kaldi-native-fbank, utf8proc, kaldi-decoder, simple-sentencepiece, JSON, Eigen
and KISS FFT licenses; the GTCRN grant; Spleeter config and paper; GTCRN model;
sherpa runtime; Spleeter ONNX models and original checkpoint; and Eigen source.
None depends on the unavailable Microsoft repository. The dylib comes from
the still-available official sherpa-onnx v2.0.1 archive with its unchanged pin.
The upscaler's build-only pip versions are not artifact URLs in its lock and
were not rebuilt by this audit.

Verification on arm64 macOS 27.2.1: rebuilding AI audio with empty source,
work and runtime directories passed, including all 70 checkpoint arrays per
stem and native timing/pitch checks. `make build`, `make test` (108 MenuCatalog,
261 Formats, 1,004 Engine tests) and `make lint` passed. The build's signing
verification passed for 73 Mach-O files. Artifact, raw-member, normalized-hash
and unsupported-normalization negative checks failed before bundling as intended.
The built app retains the original document hashes and Eigen source and ships
the dated source notice without Windows code. Other native dependencies used
existing APFS-cloned build outputs; GUI, DMG and macOS 26 checks were not run.

## Manual release checklist

Run against the release candidate on supported macOS versions (macOS 26 and macOS 27), as required by [SPEC.md](SPEC.md) section 17. Record the commit, OS, hardware, and observed results in the release review. Historical spikes below do not replace these checks.

- **DMG & installer onboarding**: Install from the signed DMG through the documented Gatekeeper **Open Anyway** flow (and verify the stamped `dist/install.sh` + `dist/install.sh.sig` installer flow via `scripts/test-install-release.sh`, [ADR 0090](adr/0090-verified-fresh-install.md)). Confirm the app runs from `/Applications`, Welcome's **Turn On** enables the Finder extension in place ([ADR 0091](adr/0091-turn-on-finder-extension-in-place.md)), and nested menus, mixed selections, and catalog updates work.
- **Transport & volume coverage**: Exercise the 5,000-path request, menu-file sandbox access, and cold launch. Check external and network volumes when validating Finder coverage.
- **File safety & Undo**: Use disposable inputs to verify new-file and Replace modes, collision numbering, cancellation, partial batch failures, Trash identity, persistent history, and Undo.
- **UI & appearance**: Check panels, editors, Finder Preview, Activity, notifications, settings, reopening, larger text, light/dark appearance, Reduce Motion, Reduce Transparency, and Increase Contrast. Verify the performance targets in `SPEC.md` section 16 (and PNG memory bound in [ADR 0048](adr/0048-compression-latency-priority.md)). *(Actual VoiceOver operation is excluded from mandatory release gates from v2.1 onward per [ADR 0047](adr/0047-v2.1-voiceover-scope.md) and [ADR 0048](adr/0048-compression-latency-priority.md); keep native labels intact and never report unrun speech checks as passed.)*
- **HDR fidelity**: Complete HDR quality and metadata checks from `SPEC.md` section 8.12 with real gain-map captures and HDR/SDR displays.
- **Upgrade survival**: Install a second build signed with the same release identity and confirm TCC privacy grants, settings, history, and Finder extension enablement survive.

Unavailable required checks remain incomplete and block a stable release. After publication, download the published assets anonymously, verify their checksums and detached installer signature, and confirm unauthenticated `releases/latest` update resolution ([CONTRIBUTING.md](../CONTRIBUTING.md#releasing), step 6).

## 6.0.0 release scope (2027-01-01)

For 6.0.0 only, the owner approved publication after automated verification,
signature checks and review pass. Manual checklist items that cannot be
run are excluded from this release gate and remain unverified. These
include the separate macOS 26 manual run and HDR display comparisons.
The local machine runs macOS 27.2.1. Unobserved behavior on this Mac
also remains unverified. No fluent reader's review of the Simplified
Chinese and Korean wording is recorded, so it remains unverified too.
The exception does not cover known failures or apply to later releases.

## v1.0.0 candidate verification (2026-10-23)

Environment: Apple M5, 24 GB, macOS 27.0.1 (26A434), Xcode 27.1,
Swift 6.4. The pre-publication checklist passes in the approved v1.0.0
environments below; anonymous published-asset checks follow publication.

### JSON memory and correctness

Measurements run the installed, self-signed Release app through its request
URL, JobEngine, staged output verification and final file commit. Each fixture
uses a disposable copy; source hashes remain unchanged. An independent checker
compares output SHA-256 against fixed expected bytes, including duplicate keys,
numeric spelling and ordering. MB and GB below are decimal.

| Fixture and operation | Input | Peak RSS | Elapsed |
| --- | --- | --- | --- |
| 50 million zero values, Pretty Print, previous implementation | 100 MB | 1,525–2,140 MB sampled | 7.0–7.6 s |
| Same dense array, streaming Pretty Print | 100 MB | 85 MB sampled | 10.1 s |
| 100 million zero values, Pretty Print | 200 MB | 72 MB sampled | 15.7 s |
| 400,000 padded records, Pretty Print | 206 MB | 56 MB sampled | 4.9 s |
| One long string, Minify | 400 MB | 49 MB sampled | 8.2 s |
| Two million object members, ordinal Sort Keys | 41 MB | 51 MB sampled | 37.3 s |
| Two 400 MB common-prefix keys, natural Sort Keys | 800 MB | 872 MB kernel high-water | 20.3 s |
| Two 900 MB common-prefix keys, natural Sort Keys | 1.8 GB | 845 MB kernel high-water | 61.0 s |
| Two base64-random keys, natural Sort Keys | 1.2 GB | 994 MB kernel high-water | 28.8 s |
| Two base64-random keys, natural Sort Keys | 2.4 GB | 1,396 MB kernel high-water | 62.6 s |
| Two base64-random keys, natural Sort Keys | 3.2 GB | 1,095 MB kernel high-water | 109.9 s |

Sampled RSS uses `ps` at 50 ms intervals and can miss peaks. Kernel high-water
values use `/usr/bin/time -l` around the actual app process, including startup.
Times measure request dispatch to committed output, not just parsing. Except
for the two previous-implementation runs, these are single observations on a
shared machine, not throughput comparisons. Random-key fixtures use Python's
seed 20261023 and base64-encoded 196,608-byte blocks, with first characters
`é` and `f`; common-prefix fixtures differ only at their final `A`/`Z`.

All listed streaming outputs pass the independent byte check. That natural
comparator still allocates two complete folded strings. The 2.4 GB and 3.2 GB fixtures
have peak physical footprints of 2.75 GB and 3.65 GB respectively; footprint
is not RSS. Resident measurements below 1.5 GB do not establish a bound for
arbitrary keys, particularly when compression and page reclamation can affect
residency. Those measurements did not establish the release gate (ADR 0029).

Instruments attach and launch recordings fail with `Failed starting ktrace
session`, including after Developer mode was enabled. Partial traces are not
accepted as evidence. `DevToolsSecurity -status` confirms Developer mode is
enabled; `ktrace info` also fails with `Too many levels of remote in path`.
The owner approved an equivalent official measurement method. Darwin
`getrusage(2)` defines `ru_maxrss` as maximum resident bytes; `/usr/bin/time -l`
reports this high-water mark after the actual host exits. The kernel rows
above include launch, request execution, verified commit and exit. They are
accepted measurements under ADR 0031, not a proof of bounded natural sorting.

The subsequent bounded comparator uses fixed caches and disk-backed UTF-16,
collation elements, numeric runs and canonical ordering (ADR 0032). The signed
Release executable SHA-256 is
`4f120d39562579087336a88a876dff6745e949572328c4dedf22a0118a421c11`.
The same full-app kernel harness measures launch through commit and exit.
These are single acceptance runs on the shared M5, not comparative speedups.

| Fixture and operation | Input | Peak RSS | Peak footprint | Elapsed |
| --- | --- | --- | --- | --- |
| Dense zero array, Pretty Print | 200 MB | 133.5 MB | 75.6 MB | 19.2 s |
| Base64-random keys, natural Sort Keys | 3.2 GB | 128.9 MB | 74.3 MB | 121.7 s |
| Secondary-weight keys, natural Sort Keys | 200 MB | 132.4 MB | 72.8 MB | 42.0 s |
| Long combining-mark prefixes, natural Sort Keys | 200 MB | 128.6 MB | 74.7 MB | 17.5 s |
| Non-ASCII numeric runs, natural Sort Keys | 200 MB | 139.7 MB | 77.2 MB | 9.5 s |

The secondary-weight pair starts with `a` plus grave/acute and then 100 million
`x` characters. The combining pair contains `a`, 50 million U+0315 marks and
one grave/acute mark. Numeric keys contain 50 million Arabic-Indic threes/twos.
Independent fixed-byte SHA-256 checks verify every complete output and unchanged
source. The largest comparator cache budget is 259 fixed 64 KiB pages, plus
fixed metadata and tables. Input-dependent comparison state spills to disk.
This source-level bound is separate from the measured resident peaks.

A Foundation-only witness exposes inconsistent comparison of long common
combining prefixes. Constructed and UTF-8-decoded strings have identical bytes
and UTF-16 units, yet their comparison direction can differ across representations
and processes. Complete UTF-16 CFStrings consistently agree with the bounded
comparator. A fixed regression checks both input orders and ascending/descending
output. ADR 0032 distinguishes the public-source defect from the untraced OS
machine code; unstable results are not preserved as an ordering contract.

### Platform and HDR checks

On the physical macOS 27 Mac, Finder's nested menu invokes HEIC-to-JPEG
conversion successfully. The final DMG-installed app retains the same catalog
version across three processes; a request created before shutdown succeeds
on cold launch with exact expected output and unchanged input. Canonical
metadata-set encoding fixes the previously unstable settings hash.
A real 12 MP capture containing both Apple and ISO
gain maps converts to SDR through the Release app in 0.90 s, at 236 MB sampled
RSS. The original remains unchanged. Output is upright, 3024 × 4032, 8-bit
Display P3, headroom 1, with neither gain map retained. Against ImageIO's SDR
reference at 512-pixel resolution, RGB mean absolute error is 1.46/255,
RMSE 1.69/255 and maximum error 13/255. These checks and inspected SDR previews
do not replace the required HDR/SDR display comparison. New-file and Replace
outputs were exercised on disposable copies. Activity's Undo removes four
new-file SDR outputs, which Finder shows in Trash, while every original hash
remains unchanged. Stopping a 1,000-copy HDR batch after 109 committed outputs
leaves all originals unchanged and no staged files. Activity's subsequent Undo
removes all 109 committed outputs. These checks use disposable copies only.

The owner compares that real capture and its SDR output side by side in
Preview on the built-in XDR display and reports no unnatural color cast or
highlight clipping in the white bag, desk or mouse. This is a human-observed
HDR-display result; screenshots do not measure HDR luminance. The owner
also reports no unnatural color cast, clipping or extreme brightness changes
in Apple Display (P3-600 nits) and Photography (P3-D65) SDR modes. The latter
reports EDR headroom 1.0. These are physical observations, not screenshot
measurements.

On macOS 26.6.2, ImageIO changes a valid ISO gain map's negative
`GainMapMin` to its positive magnitude during JPEG re-encoding. The same
input and probe preserve it on macOS 27. Changing the metadata value's
string or numeric representation does not avoid the macOS 26 defect.
Strict calibration verification correctly rejects the changed map. Image
resize, conversion and compression now retry this post-read failure as
SDR in new-file mode, with the existing warning; Replace still refuses
HDR loss. Decode, cancellation and I/O failures are not caught by this retry.
A synthetic two-color JPEG reproduces the calibration issue without private
image content. The 33 focused SDR, gain-map and compression tests pass,
including a deterministic fallback and original-preservation regression.
The updated signed Release app in the VM produces JPEG resize, HEIC
conversion and JPEG compression outputs from the affected real capture.
Activity displays the SDR warning. Independent ImageIO decoding confirms
headroom 1 and no retained gain maps; every source hash remains unchanged.
Repeating those three edits in Replace mode displays the HDR-loss refusal;
all original bytes and inodes remain intact, with no output committed.

The installed Release app also converts independently generated PQ and HLG
ramps through its normal request and commit path. The 16-bit PNG outputs
match CoreGraphics' reference-white SDR conversion exactly, retain 128
strictly increasing gray steps, have headroom 1 and contain no gain maps.
Main10 MOV inputs retain all 16 frames and their 0.1-second presentation
intervals. Their SDR HEVC outputs carry BT.709 primaries, transfer and matrix
tags. Against VTPixelTransfer's reference, maximum RGB error is 3/255 for PQ
and 2/255 for HLG; mean error is 1.16 and 0.56 respectively. Repeated-pattern
frame variation is at most 4/255 and 3/255, with no ramp-order violations.
Every source hash remains unchanged. These numerical checks do not substitute
for physical display acceptance.

On the physical Mac, Activity's Undo button removes a completed Pretty Print
output from a 50 MB dense JSON array while preserving the source SHA-256.
Finder shows the output in Trash; Put Back restores the same output inode
to its disposable test directory. No other Trash contents are changed.

Accessibility inspection finds that 12 settings toggles expose their detail
text without their visible title. Explicit labels and hints restore the
titles while retaining switch roles and values. The signed Release app's
accessibility tree verifies all 12 names; toggling progress off and on works.
Keyboard navigation reaches the progress switch and Space toggles it in both
directions. General and Text settings remain readable in light and dark
appearance and with Increase Contrast and Reduce Transparency enabled.
At the display's 1024 × 665 Larger Text setting, labels wrap without overlap,
and scrolling reaches the expanded JSON controls and final PDF options.
The original 1512 × 982 resolution and appearance settings are restored.
The owner verifies VoiceOver on the physical Mac: the menu-bar Settings
action opens settings, and the progress switch reads its name and on/off
state and can be toggled. This human verification supplements the automated
accessibility inspection; remote modifier-key forwarding did not provide
a reliable VoiceOver check in the VM.

The macOS 26.6.2 (25G83) VM installs the self-signed DMG, completes onboarding,
enables Finder Sync and performs JSON sorting with correct output and retained
input. The final candidate repeats the sort and signature checks successfully.
A same-certificate update preserves extension enablement. Through Apple
Screen Sharing, the menu-bar history Undo action moves the newly sorted
output to Trash and leaves the input SHA-256 unchanged. This verifies the
new-file UI Undo path in the VM. A separate Replace operation records the
exact original bytes and Trash backup inode, then restarts the host before
UI Undo. Undo restores those bytes and that backup inode, and removes the
backup from Trash. These checks do not prove physical display behavior or
Gatekeeper handling of a real browser download. A signature-verified copy
with an explicit quarantine attribute is rejected by Gatekeeper. After the
owner authorizes the VM-only exception, Settings → Privacy & Security →
Open Anyway and administrator authentication permit launch. Installing the
same copy into Applications then launches from `/Applications/MacEase.app`;
Gatekeeper assessments remain enabled. The published-asset download path
still requires verification after publication.

The VM image initially had SIP disabled. After enabling SIP in Recovery,
`csrutil status` and `spctl --status` confirm both protections are enabled.
Launching MacEase from Finder and converting a disposable Downloads file
then displays the actual macOS folder-access prompt. Allowing it records a
MacEase-specific Downloads grant. Installing the updated self-signed DMG
preserves that grant and Finder Sync enablement. A new Downloads conversion
succeeds without another prompt, with exact expected output and unchanged
source bytes. Earlier runs with SIP disabled are not privacy-grant evidence.

The physical Release host accepts one URL containing 5,000 distinct JSON
paths (200,153 URL bytes), commits 5,000 exact Minify outputs in 11.79 s,
and preserves every original byte. A second check selects all 5,000 originals
in Finder and invokes Minify through the extension menu. All 5,000 outputs
match and all originals remain unchanged; Finder retains focus. The 11.79 s
timing belongs to the Launch Services run, not the Finder run.

A batch of 1,000 disposable copies of a 12 MP JPEG produces 1,000 resized
outputs in 31.48 s. ImageIO fully decodes every output at 1512 × 2016; all
source hashes remain unchanged. The Settings window responds and changes
tabs during processing. A second batch with Reduce Motion enabled produces
1,000 resized HEIC outputs in 202.11 s, preserving every source hash. During
that batch, the owner confirms that the busy icon stays static and the menu
and Settings remain responsive. This is an interaction check, not a numeric
menu-bar latency measurement.

The benchmark fixture writer previously waited for video readiness before
feeding audio, allowing the two tracks to block one another. Independent
readiness and end-of-track notifications remove that cycle. The generated
60-second 1080p30 H.264/AAC fixture is 112,756,486 bytes, with a measured
14.88 Mbps video stream. An unprofiled Release benchmark compresses it to
18,582,646 bytes in 15.579 seconds. The installed Release app completes the
same input through its request and commit path in 16.928 seconds, producing
18,582,838 bytes. Independent decoding reads all 1,800 video frames and the
audio stream without errors; the source hash is unchanged. Both timings are
single acceptance observations on the shared M5. An earlier profiled run
took 79.815 seconds under heavier shared load and is not used for acceptance.
The initial complete benchmark measures the 1,000-item menu at 19 ms and 12 MP
HEIC-to-JPEG conversion at 291 ms, within their respective 30 ms and 500 ms
targets. These are M5 results, not M1 performance claims.

The final device-enabled package run passes 1,022 tests without skips:
44 MenuCatalog, 211 Formats and 767 Engine tests. Debug and Release builds,
strict lint and independent source reviews pass. The project-wide test audit
consolidates the malformed-container harness without dropping any of its
600 mutations, removes one redundant JSON flush test, and strengthens menu,
token, PNG, GIF, archive and extracted-PCM oracles. Focused before/after checks
and independent review find no lost proof. A cancellation test's short-lived
spool observation failed in the first full run. A longer multi-key fixture and
wall-clock deadline retain its cancellation, source-integrity and cleanup
assertions; both focused checks and the complete rerun pass.

Finder Sync initially omitted a separately mounted APFS volume when only
`/` was registered. Explicit mounted-root registration fixes the omission.
The signed Release extension invokes Sort Keys from Finder on that volume,
then again after rename, detach and reattach after extension startup. A
loopback WebDAV mount also exposes the menu and commits the exact expected
sorted bytes. Every source remains unchanged. These checks exercise mounted
APFS and macOS WebDAV paths, not physical USB hardware or a remote SMB server.

Activity previously counted successful SDR fallback notices as problems.
The signed Release now shows Done for 12 successful HDR resizes, with one
notice covering 12 files; Show All retains every filename. Mixed batches
report only the one actual skip or one truncated-image read failure, while
12 successful conversions remain separate. Explicit SDR conversion reports
Done without an automatic tone-mapping notice; its existing unknown-source-
provenance notice remains informational. All 40 valid source hashes remain
unchanged, and neither invalid input produces an output.

Location acceptance runs one operation for each of the ten concrete file
kinds (image, video, audio, PDF, document, plist, text, archive, JAR and folder).
On macOS 27, all 50 operations pass across Desktop, Documents, Downloads,
a separate APFS volume and iCloud Drive. The owner permits the protected
folder prompts; all source hashes remain unchanged. Output checks cover
image decoding, full audio/video decoding, PDF rotation, exact text/JSON,
archive contents, decompiled Java and the folder listing. iCloud reports the
output as ubiquitous, but account connection error 4355 prevents upload;
local provider access passes and remote synchronization is not claimed.
Only synthetic fixtures are used in iCloud Drive.

On macOS 26, all 40 corresponding operations pass across Desktop, Documents,
Downloads and a separate APFS volume. Desktop and Documents each show one
macOS permission prompt; the existing Downloads grant is reused. TCC records
all three as user-approved. Every source hash is unchanged; format/content
checks pass. The JAR check uses a separately installed OpenJDK 21 runtime.
The VM has no signed-in iCloud account; iCloud local-provider acceptance uses
the physical Mac. Separate volumes are APFS images, not physical USB devices.

For notification Undo, the owner presses Undo on the physical Mac's completed
JSON Replace notification. The restored file matches its original SHA-256
and the Trash inode recorded by the commit; persisted history marks the batch
undone. This supplements the automated Activity and VM menu-bar Undo checks.

CI remains excluded under the owner's billing decision and Actions stays
disabled. Anonymous download, published checksums and public update checking
are post-publication checks; their results belong to the release record.

## Finder Sync spike (2026-10-20)

Environment: macOS 27.0.1 (26A434), Apple Silicon, Xcode 27.1, Swift 6.4.
Minimal host app (`LSUIElement`, not sandboxed) with an embedded Finder Sync
extension (sandboxed), ad-hoc signed, built with XcodeGen.

| Question | Result |
| --- | --- |
| Does an ad-hoc signed Finder Sync extension load from `~/Applications` without quarantine? | Yes. `pluginkit -e use` enabled it and Finder spawned the extension process. |
| Does the item appear at the top level of the context menu? | Yes, as its own item (not inside Quick Actions). |
| How deep can submenus go? | Four levels verified (`Root ▸ L2 ▸ L3 ▸ L4`). Level 3 and 4 submenus may open to the left near the screen edge. |
| Do menu items keep `tag`? | Yes (`458755` round-tripped). |
| Do menu items keep `representedObject`? | No, it arrives as `nil`. |
| On which thread do action selectors run? | Off the main thread. Marking the extension class `@MainActor` crashed the extension with a libdispatch queue assertion when an item was chosen. Without it, Swift 6 mode builds and runs. |
| Does `NSWorkspace.open(urls, withApplicationAt:)` deliver files to the host? | No. LaunchServices was asked to launch, but `application(_:open:)` never received the files. |
| Does a custom URL scheme reach the host? | Yes, including from a cold start. |
| How large can the request URL be? | 5,000 paths (670 KB) with `&`, `#`, `%`, spaces and Japanese characters arrived intact. |
| Can the sandboxed extension read a host-written file? | Yes, with `com.apple.security.temporary-exception.files.home-relative-path.read-only` set to `/Library/Application Support/<folder>/`. |
| Multi-selection | `selectedItemURLs()` returned both selected files. |
| Replace flow | HEIC → PNG written, creation and modification dates copied, original moved to the Trash with `trashItem`. |
| Duplicate registrations | A second copy of the same bundle ID produced a duplicate menu item. Debug builds must use a different bundle ID. |
| Quarantined download | `spctl` rejects the ad-hoc app; launching it runs from an App Translocation path and the extension is not registered until quarantine is cleared. |

## Trim panel prefill (2026-10-21)

Environment: macOS 27, Debug host, 301 s H.264 + AAC test clips.

| Question | Result |
| --- | --- |
| Does `AVPlayerView.beginTrimming` accept a range set on the item before it starts? | The handles show it, but the Trim button stays disabled until the user moves a handle. Setting `reversePlaybackEndTime` and `forwardPlaybackEndTime` right after trimming begins moves the handles and enables Trim. |
| Does a trim ending exactly at 300 s stay within 300 s? | No. A keyframe-mode MKV trim ended at 300.6 s and an exact-mode trim at 300.001 s (audio frame granularity), so LINE's Trim prefill ends one second early. |

## HDR auxiliary images (2026-10-21)

Environment: macOS 27.0.1 (26A434), Apple Silicon, Xcode 27.1.

| Question | Result |
| --- | --- |
| What does Core Image's `hdrImage` representation generate? | ISO gain maps with `L008` samples and nested `HDRToneMap:ChannelMetadata`, for JPEG and HEIC. |
| What does an explicit `hdrGainMapImage` generate? | Apple monochrome gain maps with `HDRGainMap:HDRGainMapVersion`, for JPEG and HEIC. |
| Why did all four original JPEG geometry tests refuse replacement? | Post-encode `CFEqual` on the nested metadata-tag array reported inequality despite identical calibration values. Recursive value comparison makes the four cases pass. |
| Does ImageIO return RGB ISO raster bytes? | For generated `hdrGainMapAsRGB` files it returns `420f` descriptions and metadata, but omits `kCGImageAuxiliaryDataInfoData`. Core Image's `auxiliaryHDRGainMap` option decodes the image. |
| Which RGB auxiliary input does ImageIO write? | Packed `24RGB` finalizes for JPEG and HEIC. `32RGBA` fails finalization. Both were tested with the original ISO calibration and color space. |
| Are pointwise RGB comparisons stable after resizing? | No. RGB ISO re-encoding produced 20–21 levels of error at a color edge, while surrounding errors were smaller. Verification keeps the 16-level threshold over 3-by-3 mean absolute RGB errors; monochrome remains pointwise. |

## Document conversion boundaries (2026-10-21)

Environment: macOS 27.0.1 (26A434), Apple Silicon, Swift 6.4, macOS 26 target.
Verified with generated fixtures in the package's document and plist tests.

| Question | Result |
| --- | --- |
| Does a WebKit content rule blocking every URL also block data-URL stylesheets? | No. A data-URL stylesheet still hid the test text. A response Content Security Policy allowing only the custom local scheme blocked it while local CSS continued working. |
| Does disabling page JavaScript still allow host text extraction? | Yes. Inline page scripts did not change the text; host `evaluateJavaScript` returned the visible UTF-8 body text. |
| Does XML plist serialization retain fractional dates? | No. Binary output retained milliseconds; XML truncated them. The conversion compares typed values after serialization and rejects that loss. |
| Can `CFEqual` validate Boolean and numeric distinctions? | No. It equates NSNumber representations of true, 1, and 1.0. Typed canonical JSON comparisons preserve the distinction. |
| Are PDF thumbnail color thresholds independent of profiles? | No. The fixture's green component became 0.343 after thumbnail-to-deviceRGB conversion. Direct CGPDF drawing into an explicit sRGB RGBA bitmap retained 576 red samples under the unchanged thresholds. |

## Native media conversion boundaries (2026-10-21)

Environment: macOS 27.0.1 (26A434), Apple Silicon, Swift 6.4.
Generated fixtures run through package operations and native decoders.

| Question | Result |
| --- | --- |
| Can ImageIO decode and encode PSD and TGA here? | Both identifiers are advertised. Generated PSD composites export to PNG/JPEG/TIFF; PNG and TIFF retain decoded pixels. TGA-to-PNG round trips retain decoded pixels. This is not macOS 26 device proof. |
| Does the GIF loop property equal the Netscape field? | No. ImageIO reports total plays for finite GIFs; the stored field counts repeats after the first play. Writing the property directly into that field adds one play. Zero remains infinite; one play omits the extension. |
| Can PDFKit and ImageIO stage every PDF page into TIFF? | Yes. Two generated black/white pages retain their order, dimensions, and 144 dpi metadata. The aggregate raster budget refuses an oversized page before creating output. |
| Does the existing decoder accept AIFF-C PCM? | Yes. A generated `AIFC`/`NONE` fixture decodes the expected channels, rate, and samples; staged CAF PCM conversion retains samples exactly. An unknown compression code fails before output. |
| Which checks remain blocked here? | Final commits fail with Cocoa 256/512 under the sandbox. An independent Foundation-only probe coordinating two `/tmp` files reproduces both errors. Core Image resize fails rendering. ALAC encoders are absent from `afconvert -hf`; M4A ALAC rejects settings and CAF ALAC returns format error 1718449215. Existing lossless audio coverage also aborts with that format error. GIF quality fixtures cannot encode their H.264 source video (`-11834`). No tests are skipped for these failures. |

## TOML ownership (2026-10-21)

Environment: macOS 27.0.1 (26A434), arm64, Swift 6.4, macOS 26 target.

| Question | Result |
| --- | --- |
| Does the old TOMLKit path retain allocations across conversions? | Yes. After eight warmup conversions, forty conversions of a 512 KiB payload grew resident memory by 44,728,320 bytes when parsing and 66,306,048 bytes when writing. Both failed the unchanged 16 MiB allowance. This was one filtered Debug test run. |
| Does the owned toml++ bridge pass the regression? | Yes. Parsing, writing, and rejected partial conversions pass the same forty-iteration, 16 MiB growth checks. Final tests use separate Swift Testing child processes, autorelease pools, and `mach task_info` resident size. This checks cumulative growth, not peak usage or every possible leak. |
| Are existing conversion contracts preserved? | All 24 YAML/TOML tests pass, including seven added cases for nested local/offset dates, empty structures, escaped keys, NUL refusal, byte/value limits, and a 20,000-key table. |
| Is vendored provenance enforced? | The copied header matches SHA-256 `6b5172ad4dd6519aec67b919181fa7a38a2234131e5b2afa232dfe444819783e`. Notice generation includes its MIT license once and excludes the TOMLKit wrapper notice. A modified header in a temporary fixture fails before output. |

Commands: `swift build --package-path Packages/MacEaseKit`,
`swift test --package-path Packages/MacEaseKit --filter TOMLConversionTests`,
`swift test --package-path Packages/MacEaseKit --filter TOMLConversionMemoryTests --quiet`,
and `make lint` pass. macOS 26 runtime, full-package tests, upstream compliance
suites, app GUI, and release binary-size comparisons were not run.

## Memory and storage measurements (2026-10-21)

Environment: Apple M5, 24 GB, macOS 27.0.1 (26A434), Xcode 27.1, shared
machine (timings vary by up to 3×; memory is stable across runs). Each item
ran alone through `scripts/bench.sh <operation> <file> [preset]` under
`/usr/bin/time -l`; values are peak memory footprint. Generated fixtures: 4K
HEIC, 48 MP JPEG, 60 s 1080p H.264 15 Mbps MP4 and MKV, 30 s clip, 20 s 4K
HDR10 HEVC, 300-frame 800×450 GIF, 200-page PDF, 1 GB folder and its 539 MB
zip, 2 h Opus, 400 MB UTF-8 log, 200 MB JSON.

| Item | Before | After |
| --- | --- | --- |
| 4K HEIC resize 50%, 48 MP JPEG → HEIC | 172 MB, 410 MB | unchanged |
| 1080p 60 s compress, 30 s to GIF, GIF resize | 111, 83, 72 MB | unchanged |
| 200-page PDF to PNG, 1 GB zip extract, 4K HDR10 to SDR | 34, 7, 186 MB | unchanged |
| SHA-256 of a 539 MB file | 522 MB | 8 MB |
| Compress a 1 GB folder to zip | 1,038 MB | 10 MB |
| 2 h Opus → AAC | 143 MB | 26 MB |
| 1080p MKV → MP4 (remux) | 118–336 MB, 4–5 s | 25–32 MB, 0.6 s |
| 400 MB UTF-8 text to CRLF | 2.0–2.4 GB | 1.2–1.6 GB |
| 400 MB UTF-8 text to UTF-16 | 3.2–3.9 GB, 16–21 s | 1.8–2.0 GB, 3–4 s |
| 40 MB UTF-16 text to CRLF | 340 MB | 195 MB |
| 200 MB JSON pretty-print | 2.5 GB | unchanged |
| Images to PDF, six / twelve distinct 12 MP photos | 264 MB / refused (`frameMemoryExceeded`) | 141 MB / 194 MB |

| Question | Result |
| --- | --- |
| Why did chunked reads hold whole files? | `FileHandle.read(upToCount:)` returns autoreleased buffers; a loop inside one task never drained them. Reading inside `autoreleasepool` keeps memory flat. Outputs were byte-identical, or identical in packets and zip CRCs where container timestamps differ. |
| Where did text conversions peak? | Decoded text kept alive during conversion, an `Array(data)` copy, result regrowth, and per-unit arrays when writing UTF-16. Outputs stayed byte-identical on UTF-8, UTF-16 LE/BE and Shift_JIS fixtures with mixed CR, LF and CRLF. |
| Idle host (isolated Release build, own support folder) | 15 MB footprint after launch. After twelve batches including the text and folder items: 283 MB before, 44 MB after, 60 s later. Idle CPU 0.03–0.1%. `leaks` reports about 415 system-framework objects (20 KB) in both builds. |
| Release bundle | Archived app 21.9 MB; executable 19.0 MB, already stripped and dead-stripped. Native codecs are 14.4 MB of it, Swift 4.7 MB, `cfr.jar` 2.1 MB. DMG: UDZO 11.9 MB, ULFO 11.2 MB, ULMO 8.8 MB. |
| History writes | Each Trash-backed record rewrites the whole `history.json`: 1,000 removals took 3 s and wrote about 118 MB; 3,000 took 17 s and about 1 GB. |
| Temporary files | Each benchmark run left its sparse image folder and support folders; Formats tests left about 11 files per run (714 files, 16 MB found). |

## HDR video edit lists (2026-10-22)

Environment: macOS 27.0.1, Apple Silicon, FFmpeg 9.0.2 with x265.

| Question | Result |
| --- | --- |
| Why did x265 HLG/PQ MOV and MP4 files refuse SDR conversion? | FFmpeg writes an edit list that starts the media at the B-frame delay (1024/12288 s for 24 fps). Passthrough `AVAssetReaderTrackOutput` samples keep media presentation times, while decoded frames use edited track times, so no packet duration matched the first frame. |
| Which edit lists can SDR conversion map? | Non-empty segments at rate 1 that share one media-to-track offset. Empty edits and scaled edits still refuse with `hdrConversionUnsupported`. |
| Does AVFoundation read in-band HDR10 SEI? | Yes. x265 mastering display and content light level SEI appear as `MasteringDisplayColorVolume` and `ContentLightLevelInfo` format extensions in MP4. |
| Can SDR conversion read Matroska HEVC? | No. `AVURLAsset` reports "Cannot Open" for MKV before classification. |

## Streaming text and eager-input memory (2026-10-22)

Environment: Apple M5, macOS 27.0.1, Swift 6.4, shared machine under high load.
Standalone Swift executables compile the production conversion sources with
`-O -whole-module-optimization -swift-version 6 -warnings-as-errors`.
Minimal type stubs replace unrelated engine settings and errors. Timed text
work includes input reading, conversion, staged writing and text verification.
It excludes the host, JobEngine, unchanged-file comparison and final commit.
Input files are generated, never memory-mapped. Baseline verification maps
only its own staged output; the new verifier streams it.

`/usr/bin/time -l` prints elapsed time but cannot obtain `kern.clockrate` under
this sandbox. Maximum resident size below comes from `getrusage(RUSAGE_SELF)`
inside the executable, in bytes, converted to decimal MB. These RSS values
are not the peak-footprint measurements in the earlier table.

| Workload | Before maximum RSS | After maximum RSS | Runs per side |
| --- | --- | --- | --- |
| Read 200 MB through EncodedImageInput | 407.45 MB | 209.40 MB | 1 |
| 400 MB UTF-8 to UTF-16 | 1,616 MB | 7.70 MB | 1 |
| 400 MB UTF-8 to CRLF | 1,050–1,600 MB | 8.13–8.16 MB | 5 interleaved pairs |
| 200 MB JSON records to pretty JSON | 1,186 MB | 917 MB | 1 |

The text fixture repeats `aa\rB\nc\r\nd\n` to exactly 400,000,000
bytes. UTF-16 output is 800,000,002 bytes including the BOM; CRLF output is
520,000,000 bytes. The JSON fixture is an array of 400,000 records with short
keys and padded string values, totaling 200,000,000 bytes.
The eager-input fixture is a compact JSON object with one `payload` string
containing 199,999,986 ASCII `x` bytes, totaling 200,000,000 bytes. This measures
opaque encoded-input reading, not image decoding. The timed region hashes
every returned byte so lazy page residency cannot hide a copy.
Every before/after output hash matches; an independent fixture checker
verifies the text outputs and parses the JSON records.

CRLF elapsed medians are 3.43 s before and 1.85 s after, with ranges
3.33–4.18 s and 1.62–2.21 s. Single UTF-16 times are 3.61 s and 3.43 s;
single JSON times are 4.57 s and 4.00 s. Shared-machine load and single runs
limit timing conclusions. A preliminary executable without whole-module
optimization measured a large normalization slowdown; it does not represent
the production Release configuration and is excluded from these comparisons.

The text path retains only bounded chunks, while eager image input still
retains its required payload. JSON streams output but retains decoded input,
parser bytes and its value tree. Its result depends on document structure;
this fixture does not establish arbitrary-JSON or full-app 1.5 GB acceptance.
The existing total-file input policies are unchanged. Shift_JIS alone refuses
a single grapheme above 1 MiB, preserving per-character replacement behavior
without unbounded combining-sequence retention (ADR 0021).

Focused Swift Testing coverage checks five source encodings, multibyte and
CRLF boundaries, BOM precedence, ambiguity, replacement policies and line
numbers, incomplete input, cancellation, the grapheme guard, staged bytes,
output verification and unchanged skips. Real child-process exit tests in
both test targets verify registered support-folder removal, including duplicate
registration. PlanningTests (23 tests) and ArchiveExtractorTests (5 tests) also
leave no new matching support or scratch directories after process exit.
The full test run, app GUI and full-app Instruments measurements are not run.

## Native audio packet copying (2026-10-22)

The existing `ffmpeg-h264-aac.mp4` fixture has a 1024-sample AAC edit at
48 kHz and 96,000 audible frames. Rebuilding its compressed sample buffers
without their propagating attachments makes AVAssetWriter choose its default
2112-sample priming. Restoring only the public trim keys and output timestamps
does not preserve this source edit. Copying the opaque attachment dictionary
with CoreMedia's public copy/set APIs does; no private key names are needed.
Splitting a buffer still requires recalculating each packet's leading trim,
trailing trim, and output presentation timestamp after restoring attachments.

A standalone native remux using the production Formats sources preserves the
1024-sample edit and two-second presentation range. Independently decoding
source and output with the installed FFmpeg produces 96,000 frames each,
with identical PCM hashes and the first audible frame at index 2. A native
350–1350 ms range copy produces 48,000 decoded frames and a one-second edit.
The source reader returns required preroll before the requested start and a
final packet whose raw PTS exceeds the requested end; its output PTS remains
inside the range. Packet selection must retain those samples.

For HDR coverage, preserving the original AAC track in AVMutableMovie while
replacing its video with `x265-hlg.mov` retains non-default priming. Inserting
AAC into a fresh movie instead normalizes its priming to 2112 samples. Adding
a 250 ms empty edit to the retained audio track preserves its 1024-sample edit;
the standalone native remux also preserves this offset and its audible length.

Formats compiles with Swift 6 and warnings as errors, and the focused Swift
Testing sources type-check. Full package builds and focused test execution
remain blocked by `sandbox-exec: sandbox_apply: Operation not permitted`.
Native AVAssetReader PCM decoding also fails with AVFoundation `-11800` in
this sandbox. These probes do not establish full Transcoder re-encode or
HDR-to-SDR runtime acceptance; their regression tests require a permitted Mac.

### Container-specific follow-up (2026-10-22)

On macOS 27.0.1 with Swift 6.4, the existing MKV keyframe-trim test reproduces
a negative first audio timestamp. The source reader selects the 0.5-second
video keyframe for the requested 0.7-second start. Its first audio buffer has
raw PTS 0.490666667 s, output PTS 0.5 s, and 0.030666667 s of leading trim
across two AAC packets. The next complete audio packet starts at presentation
time 0.512 s. Whole-packet presentation timing avoids a negative start or
overlapping partial packets in containers without edit lists.

After the container-specific copy fix, `TranscoderTests` and
`AudioCopyTimingTests` pass all 19 tests, including their parameterized cases.
The original MKV expectation remains `0 <= firstAudio < 25 ms`. Native remux,
video re-encode, HDR-to-SDR, extraction, and sample-accurate audio trim checks
pass. Added checks compare decoded onset after a 250 ms audio edit in MKV,
FLV, and native PCM copied into AVI, and verify Opus CodecDelay, SeekPreRoll,
CodecPrivate, and packet timestamps after WebM-to-Matroska copying.

The focused command uses `swift test --package-path Packages/MacEaseKit`
with `--filter 'TranscoderTests|AudioCopyTimingTests'`, `--disable-sandbox`,
`--disable-automatic-resolution`, and writable temporary SwiftPM cache,
configuration, and security directories. SwiftPM's nested sandbox otherwise
fails with `sandbox_apply: Operation not permitted`. Package compilation treats
warnings as errors. `make lint` passes. The full suite and app GUI are not run.

## SVG preparation and selective ZIP reads (2026-10-26)

Release engine measurements on Apple M5 (10 cores), macOS 27.0.1 (26A434),
use five interleaved runs per comparison. Two synthetic PNGs produce identical
SVG bytes before and after the feature work: 2,817 bytes for the 256-pixel logo
and 41,649 bytes for the 1,024-pixel shapes fixture. Standard conversion
medians are 19/19 ms and 82/85 ms before/after, with overlapping ranges; no
SVG conversion speedup is established. Dedicated in-memory preparation takes
11.0 ms and 76.3 ms, with process peak RSS of 23.9 MB and 45.3 MB. Its timer
excludes the UI renderer and save commit, so it is not a conversion comparison.

The stored ZIP fixture has 1,026 entries: one unselected 128 MiB member,
one selected 34-byte text file, and 1,024 empty metadata files. Median listing,
first selected preview and close times are 9.5 ms, 6.2 ms and 0.6 ms, sharing
a process peak RSS of 19.0 MB. Each run verifies that listing creates no staging
content, preview materializes only the selected member, close removes staging,
and the closed session refuses reuse.

Exporting the 1,024 empty members through Derived commit takes 1.966 s
(1.939–2.082 s) with repeated readers and 0.105 s (0.104–0.121 s) with one
reader: 18.7 times faster for this fixture. Peak RSS remains about 22.4 MB.
An independent untimed sample identifies repeated archive-header traversal
as the previous limiter. Exact output paths and zero lengths match in every
run. This does not establish a speedup for single-member or large-payload
exports. File/code caches are warm and background GUI services remain active.
The 45 valid samples succeed; an initial relocated-binary resource-bundle
setup failure is retained and excluded before any engine measurement.

The seekable reader in pinned libarchive 3.8.10 scans the last 16 KiB for the
last complete EOCD signature without validating its comment length. Bounded
preflight must select that same signature before validating the directory;
choosing an earlier record with a matching comment length is inconsistent.
Small comment fixtures verify rejection of ambiguous tails and of ZIP64
locators outside the reader's visible tail. Disable mac-ext processing to
list AppleDouble entries explicitly and avoid hidden content reads.

## Finder Services and playback-speed timing (2026-10-28)

On this Mac, the enabled v1.1.0 Finder Sync extension appears for local
Downloads and temporary folders but not for iCloud-managed Desktop and
Documents. Root registration alone does not make those menus appear. The
Services fallback is therefore required alongside explicit directory registration.
Finder supplies `NSFilenamesPboardType` on this system: declaring only
`NSSendFileTypes` invoked the service without readable NSURL objects. Declaring
file-URL and legacy filename pasteboard types, and reading either representation,
lets the same selection enter the host operation chooser. `NSRestricted` remains
enabled; macOS may ask the user to confirm the service.

Native AAC passthrough produced a 2,112-frame priming offset at 48 kHz when
independently decoded by ffmpeg, although AVFoundation compensated for it.
Passing Float PCM to the final AVAssetWriter AAC input instead emits standard
trim timing. External decoding of actual app outputs then measured approximately
440 Hz and a maximum 8.34 ms audio/video marker difference across MOV, MKV,
WebM, AVI and FLV at 2x. The fixture contains three audiovisual amplitude markers
at 60 fps; the acceptance limit is 20 ms here, and pitch error is at most 1%.

FLV has millisecond timestamps. Without declaring that timestamp quantum,
PCM continuity inserted and removed fractional packet samples, raising the
440 Hz tone to about 450 Hz. Propagating a 1 ms quantum preserves contiguous
PCM. Repeating the independent measurement gives 440.008 Hz and at most
6.31 ms marker error. A separate Matroska fixture with missing audio packets
from about 1.0 to 1.5 seconds retains its silence and subsequent markers at 2x.

Native six-channel decoding can return AAC speaker order rather than canonical
MPEG speaker order. Speed changes currently refuse audio layouts beyond mono
and stereo instead of relabeling or downmixing them. Supporting those layouts
requires carrying explicit speaker layout through PCM normalization.

A ten-minute 128x96, 1 fps video with continuous 48 kHz audio became exactly
five minutes at 2x for both tracks. The development app's sampled RSS increased
from 98.5 MiB to a peak 130.1 MiB, rather than retaining the 109.9 MiB PCM source
in memory. This is one observation with a warm app, not a general memory bound.

The signed v1.2.0 app retained the v1.1.0 certificate and existing Desktop,
Documents, Downloads and iCloud permission switches. Nevertheless, initial
cloud reads blocked inside NSFileCoordinator's protected open. Selecting the
specific QA folders in NSOpenPanel restored access; after a complete app
restart their bookmarks resolved and both access checks returned Readable.
Finder Services then wrote 480x270 on Desktop and in Documents, including
a collision-numbered output after restart. Downloads' normal Finder Sync
menu wrote 360x203. No Full Disk Access or TCC reset was used. The OS wait
is not forcibly interrupted; Settings documents explicit folder selection
and app restart as recovery.

A folder bookmark followed a renamed QA directory, reported denied after
permissions were removed, and returned to Readable after they were restored.
Removing its list entry retained the directory. A read-only mounted DMG was
registered, detached, shown as Unavailable, and removed from the list without
remounting it. Welcome's Add Folder and the Files and Folders settings link
were exercised on the signed app.

An 8 kHz human-speech fixture exposed an unsupported AAC bitrate in the native
PCM writer path. Reusing the existing nearest supported bitrate selection
fixes 8, 16 and 22.05 kHz inputs; regression checks preserve the 440 Hz pitch
within 1% and the two-second duration within 20 ms. Speech material is from
the [Open Speech Repository](https://www.voiptroubleshooter.com/open_speech/american.html),
OSR_us_000_0010_8k.wav; it is used for local testing, not bundled with MacEase.

## Photo and video editor acceptance (2026-10-30)

On macOS 27.0.1, AVPlayer applies the shared Core Image geometry/color
composition during native playback. Unsupported containers use a cancellable
720p H.264/AAC preview; closing the editor removes its registered staging file.
Export continues to decode the original. Source packet presentation timestamps
are required for VFR frame stepping because a constant-rate playback copy
cannot identify every original frame.

A 24-megapixel JPEG and 4K video remained interactive on Apple M5. A fifteen
minute signed-app RSS sample peaked at 355.94 MiB and ended at 201.89 MiB;
closed-editor samples did not increase monotonically. This observation is not
a general upper bound. See [v1.3.0-validation](https://github.com/TKY-27/MacEase/blob/6a52ed80e382d1f27b5c2176c345f6113356ee78/docs/v1.3.0-validation.md) for output and UI evidence.


## Segment editing and low-space extraction (2026-10-30)

The v1.3 editor mounted its AVPlayerView only when playback started and issued
an exact seek before every play. The revised editor keeps its player surface
mounted, awaits a prepared first frame, and reuses unchanged composition and
position. Physical 1080p/4K play and resume checks showed content in the first
captured frames. The brief original blackout was not captured with temporal
instrumentation, so its precise duration and complete elimination are not
established by these sampled screenshots.

An optimized Engine comparison used identical 24MP, 1080p and 4K fixtures,
five alternating fresh processes per side per fixture, against v1.3.0 source
`b204f82`. Warm varying 960px photo edits fell from median 19.99 ms to 2.27 ms;
1600px edits fell from 22.50 ms to 5.18 ms. Cached prepared images remove
repeated full-source preparation. Cold open plus first photo increased from
70.95 ms to 101.36 ms and process peak RSS from 73.23 MiB to 113.36 MiB.
These are Engine measurements with complete output pixel reads, not app/UI
latency or whole-app memory measurements. Preview resampling is not pixel
identical: the cropped interactive sample was 960x639 instead of 960x640;
the settled 1600x1067 dimensions matched and mean RGB difference was 0.93/255.
Full-resolution export remains independent of these bounded previews.

Exact video seek medians were 34.98/33.06 ms at 1080p and 208.31/208.74 ms
at 4K, with overlapping ranges. No video seek speedup is established. Initial
open, playback preparation and first frame increased from 144.77 to 167.37 ms
at 1080p and 176.37 to 187.11 ms at 4K. The permanent player surface addresses
presentation churn; it does not make initial native composition free.

On a disposable 512 MiB APFS volume, HatchZip refused an extraction with
60 MiB free before changing the archive. With 167,780,352 bytes free it
successfully extracted 268,435,456 bytes, and independent output hashes matched.
Checkpoint/crash tests cover both ZIP truncation and tar.gz stream hole punching.
Output quarantine is present before those destructive checkpoints.

APFS treats some Unicode-normalized paths as aliases even on case-sensitive
volumes. ZIP members beyond one 512-entry batch can otherwise collide after
source bytes have been released. Probing the complete member tree with exclusive
creation on the actual destination filesystem rejects such aliases before any
source mutation. Case and directory aliases receive the same check.

Upstream HatchZip reports an orphaned session whenever its primary input is
missing. Missing input does not imply completed extraction. MacEase permits
orphan completion only after its durable finishing state; moving a partially
consumed archive then restoring it preserves recovery and all expected outputs.
See [v1.4.0-validation](https://github.com/TKY-27/MacEase/blob/6a52ed80e382d1f27b5c2176c345f6113356ee78/docs/v1.4.0-validation.md) for acceptance evidence and remaining limits.


## v2 editing, organization and current SDK (2026-11-01)

On Apple M5/macOS 27.2/Xcode 27.2, synthetic Apple HDR gain-map fixtures need
calibration metadata for ImageIO to recognize their headroom. Tests now verify
native headroom greater than one before conversion assertions. Comparing XMP
by namespace and value avoids failures from unordered RDF-property serialization;
ordered arrays and actual HDR headroom mutations remain significant. This
fixture repair required no production HDR-decoder fallback.

The default 120-second production watcher delay moved an isolated new file
124.766 seconds after creation following app restart. Three files restored by
batch Undo remained suppressed. A separate overlapping-model probe took about
296 seconds, so the stability delay is not a completion-time guarantee.

Paired optimized measurements against `541804b` retain equivalent source-preview
pixels and similar RSS. Warm photo updates, video frame retrieval and native
export measurements do not establish a general speedup. API timings are not
whole-app memory or native-player UI seek measurements. The standalone idle
watcher CPU sample is below useful measurement resolution. See
[v2.0.0-validation](https://github.com/TKY-27/MacEase/blob/6a52ed80e382d1f27b5c2176c345f6113356ee78/docs/v2.0.0-validation.md) for samples, output verification and limits.


## PNG work-buffer reclamation (2026-11-02)

On Apple M5/macOS 27.2, a 48 MP photograph compressed to 10,000,000 bytes
reproduced a 1,697,923,072-byte actual-app resident peak. A standalone run
reproduced the same class of peak. Process region summaries showed about
500 MiB resident in empty large-allocation regions. Allocator pressure relief
reported zero reclaimed bytes, and immediate Core Image rendering with cache
clearing did not resolve the peak. Neither diagnostic change was adopted.

Apple documents [deferred reclamation in xzone malloc](https://github.com/apple-oss-distributions/libmalloc/blob/main/doc/xzone_malloc.md):
freed pages can await a kernel decision before decommit. That behavior is
consistent with these region observations; ordinary live-allocation statistics
alone do not account for the observed resident high-water mark.

Scoped anonymous mappings for PNG filter and compression workspaces reduced
a prototype peak to 1,380,696,064 bytes, with identical encoded and rendered
output. Foundation's [Data deallocator](https://developer.apple.com/documentation/foundation/data/deallocator)
supports unmapping owned storage. The compressed result copies only written
bytes; the workspace keeps its full allocation length until release. No
process-wide allocator setting or memory budget changed. Production and
actual-app acceptance are recorded separately in [v2.1.0-validation](https://github.com/TKY-27/MacEase/blob/6a52ed80e382d1f27b5c2176c345f6113356ee78/docs/v2.1.0-validation.md).

A direct successful `munmap` was followed by `mincore` returning success with
an unknown/nonresident state on this host. That return code is not a valid
release oracle. A self Mach region query instead verified the absence of a
readable mapping after success, cancellation, partial output and failure.

Later stage-triggered sampling localized a 1,577,287,680-byte diagnostic peak
to the final 5,832-pixel-wide lossless attempt, closely matching the separate
1,578,893,312-byte uninstrumented run. The captured regions included 529.2 MiB
resident in empty large allocations, 142.6 MiB in live large allocations and
183.1 MiB in IOSurfaces. The commit and the harness's extra verification decode
were below that peak. A previous instrumented run reclaimed more pages and
peaked at 1,390,329,856 bytes; instrumentation cannot replace acceptance runs.

This supports reducing large allocation churn and removing full-frame RGB
intermediates rather than increasing the budget or purging the process
allocator. ADR 0046 records the row-based and mapped-index implementation.
The evidence lives under `build/v2.1.0/png-perf/mapped-stage-diagnostic-20261102-154549/`.


## Audio copy and MP3 gapless output (2026-11-05)

The pinned FFmpeg/libmp3lame output uses a Lavc encoder identifier in the Xing
frame. On this host, AudioToolbox includes encoder delay and padding for that
identifier. Setting the stream encoder identifier to the actual `LAME3.100`
implementation makes AudioToolbox honor the gapless fields. Independent FFmpeg
decoding also verifies the resulting frame counts.

For short inputs spanning a frame boundary, the pinned FFmpeg path can report
insufficient final padding: 1,153 input frames decode as 1,199 frames, with
1,681 rather than 1,727 padding frames. The output adapter now derives padding
from successfully streamed input frames and the Xing coded-frame count, retains
the existing delay, and updates the standard CRC-16/ARC field. Both independent
decoders return exact lengths for CBR/VBR boundary fixtures.

The pinned FFmpeg `-n` invocation can return success when an output already
exists. The MP3 adapter explicitly refuses an occupied output before launching.
Commit-boundary collision protection remains authoritative for user files.

An Opus track shorter than its surrounding video exposed a copied Ogg duration
error. Granule positions must follow decoded audio packet frames and final
discard padding, rather than the overall video duration or rounded container
timestamps. Exact decoded sample comparisons cover the longer-video case.

## Incomplete downloaded media (2026-11-05)

The supplied TikTok short link resolves to a 1080 × 1400 source with only one
actual video resolution. Its MP4 contains 590 valid video packets, 460 audio
packets and 3,343 trailing eight-byte H.264 type-zero samples. Strict decoding
fails on those samples. An isolated remux removing only that verified empty tail
preserves valid payload hashes, PTS/DTS, durations and audio skip/discard fields,
and strict decoding succeeds. This observation does not justify accepting other
corrupt input or inventing unavailable source resolutions.

yt-dlp normally skips unavailable HLS fragments. A local HTTP fixture with a
missing middle fragment confirms that `--abort-on-unavailable-fragments` is
needed to reject an incomplete download before commit.

## HE-AAC track descriptions (2026-11-05)

A TikTok MP4 with HE-AAC audio reports `aac ` at 22,050 Hz in its
`CMAudioFormatDescription`, while `AVAssetReaderTrackOutput` with unspecified
PCM rate returns 44,100 Hz buffers. An HE-AAC M4A copy behaves the same even
though its media timescale is 22,050, so the timescale is not a reliable hint.
`CMAudioFormatDescriptionGetRichestDecodableFormat` and
`kAudioFormatProperty_FormatList` both return the `aach` 44,100 Hz layer first;
AAC-LC files return their declared layer unchanged. `AVAudioFile` already reports
the HE-AAC layer for audio files. Before the fix, extraction to WAV, FLAC and MP3
kept 95,570 of 176,400 interleaved samples from a 2-second fixture, and the
owner's 21.8-second file produced an 11.8-second MP3.

AudioToolbox decodes the corrected LAME MP3 of that file with one extra
1,152-sample tail frame, while FFmpeg honours the gapless header exactly
(957,440 frames, zero lag). The header fields are consistent: 833 frames ×
1,152 − 576 delay − 1,600 padding. The extra frame depends on length, not
content: across 360 CBR lengths (128/192/320 kbps, 44.1/48 kHz, 19–70 s),
341 decode exactly, 7 gain 1,152 samples and 12 show the 36–37 sample padding
case corrected above. AudioToolbox reads long CBR packet counts from the Xing
byte field when the encoder tag names LAME; without that name it ignores mono
gapless data. Subtracting the tag frame from the byte field truncates 177 of the
360 lengths by 1,152 samples, so that correction is rejected.

## AAC priming in Matroska (2026-11-05)

The bundled FFmpeg decodes the MP4 fixtures to 96,000 AAC-LC and 88,200
HE-AAC/HE-AAC v2 stereo frames. Their edit lists skip 1,024 and 4,224 frames;
the final packets carry 256 and 1,784 frames of padding. `ffmpeg -c copy` to
MKV keeps all 95 and 46 packets, writes `CodecDelay` 21,333,333 and 95,782,313
ns, puts `DiscardPadding` on the last block and moves block times by the delay.
For HE-AAC it writes `SamplingFrequency` 22,050 with `OutputSamplingFrequency`
44,100, and its MKV decodes to the MP4 length.

MacEase's earlier MKV dropped the priming packets, the 128-frame partial packet
and the padding metadata. FFmpeg decoded it to 96,256 AAC-LC frames and 88,064
HE-AAC frames; HE-AAC lost its first 1,920 audible frames and played 43.5 ms
early. Its `SamplingFrequency` 44,100 HE-AAC header also failed MacEase
decoding with AudioConverter `bada`. The fixed MKVs decode byte-identically to
the MP4s.

AudioToolbox decoding every AAC-LC MKV packet and dropping 1,024 frames matches
AVAssetReader's edit-list decode within 7.5e-8. For HE-AAC packets,
AVAudioConverter decodes `aac ` at the 22,050 Hz core rate; at 44,100 Hz it
fails with `bada`. `aach` at 44,100 Hz matches AVFoundation within 5.7e-7 for
HE-AAC v1, but holds 962 frames until end of stream and rejects HE-AAC v2 stereo
input. MacEase still decodes Matroska HE-AAC at its core rate.

AVAssetWriter does not apply trims synthesized for Matroska packets. Presented
timestamps with `TrimDurationAtStart` and output timestamps kept the MP4 length,
but the priming still played: audio was 1,024 (AAC-LC) and 4,224 (HE-AAC)
frames late. AVAssetReader-style media timestamps made AAC-LC 2,048 frames late.
Untrimmed priming before the session start at 0 stalled `finishWriting` after
every packet was appended. Dropping whole priming packets kept AAC-LC exact and
HE-AAC 128 frames late, but drops packets a native copy otherwise retains.
CodecDelay regression checks (2026-11-05): a PCM block at 100 ms with 2 ms
delay previously placed retained samples at 98 ms and trimmed them again at a
100 ms range start. Advancing by the removed frames preserves their positions,
also across padded laces and direct PCM extraction. HE-AAC MKV-to-FLV copying previously shortened the first
packet interval by about 3 ms; a shared offset keeps intervals within the 1 ms
container quantum. AAC SimpleBlocks without durations copy using core-rate frame
durations. A modified MP4 edit list and roll group exposes 65 priming packets;
the copy now refuses the bounded lookahead. Int64.max delay and zero or excessive
explicit ASC core/SBR rates throw instead of trapping or writing invalid headers.
Placing each block at its own delayed time instead decoded the AAC-LC MKV
16 frames short: the first audible block is stored at 21 ms, 0.333 ms before
the 21.333 ms CodecDelay ends, and the start trim cut those frames. Blocks within
the 1 ms quantum of the running frame position now continue it.

## Quick Look preview extensions in Finder (2026-11-17)

A view-based Quick Look preview extension (`QLIsDataBasedPreview` false),
ad-hoc signed, sandboxed and enabled through `pluginkit`, was tested on
macOS 27 in Finder's preview pane and the Space-bar panel. It declared HTML,
source code, plain text, Markdown, JSON, JPEG, PNG, MPEG-4 movie, MP3 and
MPEG-4 audio.

- Finder used the extension for Swift and Python sources, JSON and Markdown,
  in both the preview pane and the panel.
- The system preview still won for HTML, plain text, JPEG, PNG, MPEG-4 movie
  and M4A audio, although each type was declared explicitly.
- Buttons and scrolling inside the extension received mouse input.
- Real keystrokes never reached a focused `NSTextView`, in the pane or the
  panel; Finder type-select consumed them and changed the selection.
- Pressing Finder's View menu item through Accessibility opened the preview
  pane, so a host with Accessibility permission can show it.

Finder-native previews therefore cannot replace system previews for media,
HTML or plain text, and cannot provide text editing. Richer viewing requires
a host-owned panel.

## Finder-docked host panel (2026-11-17)

An unsandboxed accessory process with Accessibility trust created an
`AXObserver` on Finder for focused-window, moved and resized notifications and
placed a borderless, non-activating `NSPanel` at the focused window's right
edge with the same height. `order(.above, relativeTo:)` with the Finder window
number, matched by PID and bounds from `CGWindowListCopyWindowInfo`, kept the
panel directly above that window in the on-screen order.

- Moving and resizing the window through Finder scripting moved the panel to
  the new edge and height within a second.
- Bringing another Finder window to the front retargeted the panel to it.
- Finder scripting returned the front window ID, its bounds and the selected
  items' URLs to `NSAppleScript`.
- A window touching the screen's right edge pushed the panel off-screen; the
  panel needs a left-side or inset fallback there.

Visual seams, full screen, Spaces, Finder tabs and keyboard focus inside the
panel were not observed in this run.

## Finder pane motion sampling (2026-12-03)

On macOS 27.2.1 (26B131), a separate AppKit process moved a borderless window
horizontally by four points per display-link callback, reversing every 50
callbacks. A second process positioned its own NSPanel against the moving
edge. Before each update, one on-screen CG window-list snapshot recorded both
edges. Each run discarded 20 warm-up callbacks and recorded 300 more. The
median callback interval was 8.33 ms. All distances below are absolute points.

| Follower | Median | 95th percentile | Maximum | Behind previous sampled edge |
| --- | ---: | ---: | ---: | ---: |
| 30 ms coalescing | 16 | 24 | 24 | 293 / 299 intervals |
| Single-ID display-link read | 4 | 4 | 8 | 0 / 299 intervals |

The last column counts follower positions outside the interval between two
consecutive target observations. Target bounds sometimes advanced by more
than four points between reads. The new follower stayed within one observed
update in this run. Both followers used public CG metadata and AppKit frame
updates. The baseline substitutes immediate knowledge of a position change
for AX delivery and omits the old AX/CG rematch, shadow and ordering costs.

The shell reported no Accessibility trust. A Finder scripting attempt to
create a measurement window timed out. The 600-point floor is a layout
allowance, not a measured Finder minimum. These samples measure window bounds,
not displayed pixels, the initial notification delay, a loaded preview or
physical mouse drags. They do not establish a timing bound under load or verify
Finder resizing, visibility, Spaces, native full screen or visual flicker.

## Docking against real Finder (2026-12-03)

Measured on macOS 27.2.1 (26B131) on a Retina display, without Accessibility
trust for the shell or for MacEase Dev. Finder windows were created, moved and
closed with Finder scripting. A standalone AppKit process stood in for the pane.
It read the Finder window's WindowServer bounds on every display-link callback,
set its own frame and checked the window order. The app build was not measured.
Its Accessibility grant was reset during the run and not granted again, so it
showed the permission notice.

**Identity and shape.** Finder scripting's `id of Finder window` equals the
window's CGWindowID. At 2x, the transparent run along a Finder window's
top-right corner matched a 16-point continuous `CALayer` corner within one
pixel from the fourth row down. Radius 15 or 18 differed by two to three pixels.
The first three rows were one to five pixels wider because of the window edge.

**SkyLight groups.** `SLSAddWindowToWindowMovementGroup` and
`SLSAddWindowToWindowOrderingGroup`, called with a Finder window as parent and
the stand-in as child, returned 0. However, the stand-in did not follow three
scripted Finder moves or a Finder raise. Within one process, `setFrameOrigin`
on the parent also left a grouped child behind, because scripted moves bypass
the group. `SLSMoveWindowWithGroup` on the parent moved the child by the same
offset. Across two processes, the child's process added its window to the
other process's window group, with result 0. The parent's process then called
`SLSMoveWindowWithGroup`: the parent moved from (200, 582) to (260, 300) and
the child stayed at (400, 582). WindowServer accepts cross-connection group
membership but does not apply it. The ordering group did not raise the child
with Finder's window, nor with a same-process parent raised by
`orderFrontRegardless`.

**Following real Finder.** A separate process read the window list every 2 ms.
One `osascript` run sent 162 `set bounds` events to Finder in 8-point horizontal
steps over 1.45 s, about 9 ms and 890 points per second. The pane was 360 points
wide. Distances are absolute points.

| Layout | Motion | Samples (moving) | Visible gap p95 / max | Pane edge lag p95 / max | Top offset p95 / max | Order |
| --- | --- | ---: | ---: | ---: | ---: | --- |
| Flush, above Finder (ADR 0088) | 8 pt horizontal | 2,937 (309) | 8 / 16 | 8 / 16 | 1 / 4 | Finder in front in 10 samples; 5 reorders |
| Tucked 16 pt, below Finder | 8 pt horizontal | 2,197 (199) | 0 / 0 | 8 / 16 | 0 / 1 | directly below in every sample |
| Tucked 32 pt, below Finder | 8 pt horizontal | 2,396 (159) | 0 / 0 | 8 / 16 | 0 / 0 | directly below in every sample |
| Tucked 32 pt, below Finder | 6 pt vertical | 2,571 (160) | 0 / 0 | 0 / 0 | 6 / 12 | directly below in every sample |

The tuck hides horizontal lag up to its width, along with Finder's rounded
corners. Vertical lag still shows as a step at the top and bottom of the joint.
Extrapolating Finder's velocity one frame ahead reduced the vertical top offset
p95 from 6 to 0 points, but left the maximum at 12. With 8- and 6-point diagonal
steps, it overshot to maxima of 24 points horizontally and 18 vertically,
because scripted steps arrive irregularly. Once, right after Finder created
its window, `order(.above, relativeTo:)` from an inactive accessory process
left the stand-in directly below Finder.

**Translucency.** A magenta stand-in was tucked 48 points under a Finder window
and captured in a 200 × 600-point region around the joint. A pixel counted as
tinted when red and blue each exceeded green by 0.12. At the right edge, beside
the file list and toolbar, 581 of 240,000 Finder-side pixels (0.24%) were
tinted. At the left edge, 29,284 (12%) were tinted, because the sidebar shows
windows behind it. A pane docked on the left cannot be tucked.

The samples come from WindowServer bounds, not displayed pixels. Finder was
moved by scripting, not by physical mouse drags. Spaces, Mission Control,
native full screen, Finder tabs, the divider and its cursor, and restoration
after a crash were not exercised.

## Hardened Runtime (2026-11-24)

Xcode 27.2 reports `Disabling hardened runtime with ad-hoc codesigning` even
with `ENABLE_HARDENED_RUNTIME=YES`. Explicit `OTHER_CODE_SIGN_FLAGS=--options runtime`
produces `flags=0x10002(adhoc,runtime)`. With those flags, launching the Debug
extension fails loading `MacEaseFinderSync.debug.dylib` because the process and
library have different Team IDs. `ENABLE_DEBUG_DYLIB=NO` builds ordinary Debug
executables without debug/preview dylibs, preserving library validation.

App-hosted testing additionally fails loading Xcode's generated
`Engine_182734612EC35C_PackageProduct.framework` with the same Team ID error.
Removing the direct test/package dependency eliminates that framework but
still fails `dlopen` of `MacEaseAppTests.xctest` with the same error. Retain
the original linkage and test cases; isolate the measured
disable-library-validation requirement in the separate `DebugTests` host.
It has its own `.tests` bundle ID, URL scheme and support folder. Normal Debug
and Release hosts do not receive that entitlement.

On arm64 macOS 27, copies of the pinned bundled executables were signed ad hoc
with `codesign --force --sign - --options runtime`, initially without runtime
exceptions. The configured self-signed identity also has no Apple Team ID.
All execution measurements here use ad-hoc signatures. Equal behavior with the
self-signed release identity is inferred, not measured; no identity was created
or modified for these checks.

| Executable | Failure without exception | Narrow exception and observed result |
| --- | --- | --- |
| `media-tools/bin/python3.14` | `import ssl` fails loading `_ssl.cpython-314-darwin.so`: `mapping process and mapped file (non-platform) have different Team IDs` | `disable-library-validation`: SSL, hashing and socket imports succeed. |
| `media-tools/bin/ffmpeg`, `ffprobe` | `-version` aborts with the same Team ID mismatch after fixing install names. | `disable-library-validation`: both version commands succeed. |
| `media-tools/bin/node` | A JavaScript calculation exits on signal 5: `Fatal process out of memory: Failed to reserve virtual memory for CodeRange`. | `allow-jit`: the calculation succeeds, printing `333283335000`. |
| `ai-audio/bin/sherpa-onnx-offline-denoiser`, `sherpa-onnx-offline-source-separation` | `--help` aborts loading `libonnxruntime.dylib` with the same Team ID mismatch. | `disable-library-validation`: both help commands exit 0. |

Hardened dyld additionally rejected FFmpeg's versioned dylib symlinks when the
library ID used the physical filename instead of its referenced ABI filename:
`security level requires its leaf name to match requested 'libavdevice.63.dylib'`.
Keeping the original ABI basename in `LC_ID_DYLIB` fixes this independent issue.
The libraries and Python extension modules themselves need no exceptions.
The upscaler contains Core ML model resources, without a shipped Python runtime;
CFR is a JAR using separately installed Java. Neither adds bundled Mach-O code.

Apple documents the [library validation](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.cs.disable-library-validation)
Team ID rule and the host's required [Apple Events entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.security.automation.apple-events).

### Host App Sandbox assessment

- `RequestRouter.swift` reconstructs URLs from authenticated path strings. The token authenticates requests; it grants no sandbox file access.
- `OrganizationStore.swift` persists ordinary bookmarks. A sandboxed design needs scoped directory grants with lifetime and stale-bookmark handling for jobs, history and automatic organization.
- `FileCommitter.swift` writes siblings, replaces originals, moves files to Trash and restores them. SPEC 3.5 needs grants covering staging, parents and Undo across launches; source-file permission alone is insufficient.
- `MediaToolProcess.swift` launches bundled executables with paths. Helpers can run sandboxed, but need inherited permissions or scoped IPC/file descriptors and compatible child entitlements; spawning does not escape the sandbox.
- `FinderWindowTracker.swift` uses cross-process Accessibility; Apple's sandbox restrictions conflict with the current docking design. `FinderSelectionReader.swift` needs separate Finder scripting authorization under App Sandbox; the Hardened Runtime entitlement alone is insufficient.
- `MenuFileWriter.swift` writes real-home Application Support, read through the extension's temporary exception. Container-relative storage requires shared storage/IPC and migration, including checking App Group eligibility for self-signed distribution.
- `UpdateChecker.swift` can keep checking GitHub with outbound-network permission. Downloads need outbound permission; local sharing needs inbound permission. Networking alone does not prevent sandboxing.
- Retain the unsandboxed host for this Finder-first contract. Treat host sandboxing as a separate authorization and workflow redesign, with full Replace/Undo and Preview acceptance, rather than a build-setting toggle.

These are architecture findings, not a sandboxed-prototype validation. See
Apple's [file access](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)
and [sandbox restrictions](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox).

`make test` passes all 1,334 package tests (76 MenuCatalog, 261 Formats, 997
Engine), with no skips. `make test-app` passes all 79 existing app-hosted tests
in `DebugTests`; its host remains hardened. Debug bundle inspection finds 73
Mach-O files, all with `flags=0x10002(adhoc,runtime)` and strict signatures.
The normal Debug host launches, and every bundled helper launches. Disposable
age encrypt/verify/decrypt, HatchZip ZIP extraction, GTCRN denoising and Spleeter
separation jobs succeed from the built bundle without further exceptions.

The shared signature verifier rejects real Mach-O copies signed without
runtime flags, with an extra helper library-validation exception, with missing
host Automation access, or with extra host library-validation access. Exact
host/helper signatures pass. Forced signing under macOS `/bin/bash` 3.2 passes
for both plain helpers and the AI dylib/executables. A subsequent cached
signing call preserves the binary modification time. CI and release workflows
now invoke `make bootstrap` so all required runtimes exist before app building;
workflow YAML parses locally, but GitHub Actions was not run.

`make test-device` also passes all 1,334 package tests with no capability skips,
then all 79 app-hosted tests. The build prerequisite verifies runtime flags and
exact entitlement sets for all 73 normal Debug Mach-O files.

`MACEASE_ALLOW_ADHOC=1 make dmg` succeeds. The read-only mounted DMG app has
73 Mach-O files; every file has runtime flags, its exact expected entitlement
set and a passing strict signature. Deep/strict app verification and strict
DMG-container verification pass. The mounted host remains running for eight
seconds before explicit termination. A supplemental `CFFIXED_USER_HOME`
profile-menu isolation assertion fails; this does not establish an isolated
launch profile. Every mounted helper launches, including the same disposable
age, HatchZip and AI inference jobs. With `MACEASE_MEDIA_TOOLS` pointing into
the mounted DMG, `AudioCodingTests/audioToolboxDecodesEveryMP3AndAACOutput`
passes (one test exercising real MP3/AAC encoding and independent decoding).

The real self-signed identity, macOS 26, Finder extension operation and Finder
Automation consent were not exercised. Two pinned ONNX Runtime notice URLs
returned HTTP 404; the local build uses copies from the installed app whose
SHA-256 values exactly match `Vendor/ai-audio.lock`. Cold-network bootstrap
and remote CI remain unverified.

## Freeze-frame composition scaling (2026-11-24)

Environment: macOS 27, Apple Silicon, Swift 6.4. Verified with a 30 fps H.264/AAC
MOV fixture with distinct per-frame colors through `VideoEditorPlayback`,
`AVAssetImageGenerator`, and `AVPlayer` with `AVPlayerItemVideoOutput`.

| Question | Result |
| --- | --- |
| Does `insertTimeRange` + `scaleTimeRange` hold a single frame in `AVPlayer`? | Yes, for both 2 s and 30 s freezes, including transitions from normal segments before and after the freeze. |
| What happens when `start..<end` spans one frame duration from a non-frame-aligned `start`? | `insertTimeRange` captures both the frame covering `start` and the following frame, so `scaleTimeRange` flips to the next frame partway through the freeze. Inserting a 1-nanosecond slice at `start` (`min(1 ns, end - start)`) and scaling it to `freezeDuration` isolates strictly the single frame covering `start`. |
| Does `AVVideoComposition(applyingFiltersTo:)` animate fades during `AVPlayer.play()` over a scaled freeze? | Not with defaults: `filtered.frameDuration` reflects the scaled sample duration and `sourceTrackIDForFrameTiming` tracks the single video sample, freezing filter output across playback. Setting `frameDuration = 1/30 s` and `sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid` when the timeline contains a freeze segment makes real playback animate fades identically to export. |

## Integrated editor playback timing (2026-11-24)

The freeze slice also works at one tick of the 60,000 composition timescale.
The existing unaligned-start test holds the same frame through 30 seconds;
the 2-second freeze animates fades during actual AVPlayer playback.
Composition track scales, inserted ranges, audio intersections, ramps and filter
frame timing now use 60,000 rather than nanoseconds.

On macOS 27, mixing AAC source audio and reversed float-PCM staged audio on
one composition track produces a ready-to-play item but no rendered audio.
Separate audio tracks per source restore rendering. An app-hosted audio tap
measures nonzero samples across six seeks/replays spanning a freeze and the
staged reversed source. The staged source remains lossless PCM.

## Editor annotation rasterization (2026-11-24)

Apple M5, macOS 27.2.1, Swift 6.4.2, Debug. The measurement renders heavy
system-font text into a 1280 by 720 bitmap, using a 1920 by 1080 reference.
Each case runs 10 warmups and 120 measured iterations.

| Text annotations | Content cache | Median ms | p95 ms |
| --- | --- | --- | --- |
| 1 | Miss | 0.3045 | 0.8542 |
| 1 | Hit | 0.0010 | 0.0010 |
| 50 | Miss | 59.8582 | 105.5526 |
| 50 | Hit | 0.0208 | 0.0216 |

Rebuilding 50 annotations exceeds a 30 fps frame budget. Preview and export
now share a content-keyed one-entry bitmap cache. Content, geometry or output
size changes still incur a miss. These measurements include bitmap generation,
Core Text and cache lookup, excluding decoding, frame-index lookup, Core Image
GPU compositing, encoding and UI latency. They are not end-to-end frame times.
These were baseline measurements from the former EditorOverlayMeasurements
suite. Current editor measurements run through `scripts/bench.sh editor.photo`.

## Editor reverse and overlay frame timing (2026-11-24)

Verified on Apple M5, macOS 27.2.1 (26B131), using the installed Xcode SDK.
The synthesized `reverse-open-gop-vfr.mp4` fixture contains HEVC open GOPs,
leading B frames and variable presentation intervals. For example, the
0.75-second I frame decodes before B frames presented at 0.625 and 0.583333
seconds. Stopping a decode-order index at that I frame omits displayed frames.

An edit list also changes compressed sample timing. On this fixture,
`AVSampleCursor.presentationTimeStamp` and a compressed sample's
`presentationTimeStamp` include the 0.25-second media offset; decoded frames
start at output time zero. A compressed sample at 0.541666667 seconds has
`outputPresentationTimeStamp` 0.291666667 seconds. Zero-duration edit-list
markers and non-presented samples must not enter the display-frame index.
Indexing positive output durations and output presentation timestamps matched
all six selected frames of the 0.26–0.70-second reverse range. The regression
compares every reversed frame with all forward candidates and checks variable
frame durations. Container proxies additionally use the original source's
frame intervals for redaction selection.

At 23.976 fps, `CMTime(seconds:preferredTimescale: 60000)` truncates the
first frame boundary plus four microseconds into the preceding frame. The
boundary is 1001/24000 seconds. Nanosecond lookup preserves the intended frame;
the regression checks both the rendered freeze preview and frame-fetch output
against a patterned source with a redaction active only in that source frame.

The reverse implementation reads compressed timing once, then decodes forward
once into independent LZ4-compressed pixel frames. It reads these frames in
reverse order and preserves their presentation intervals. Compression operates
in 64 KiB blocks and never retains a decoded GOP. The container decoder's
presentation reorder queue is disabled for this operation; disk metadata
supplies ordering. Each retained source pixel buffer is checked against the
256 MiB budget. Native codec reference surfaces, GPU workspaces and the optional
geometry processor are separate from that retained-frame budget; process peak
memory is measured separately. Streaming uses Apple's Compression filters:
https://developer.apple.com/documentation/compression/outputfilter

The 8K PQ regression uses four 7680×4320, 10-bit biplanar frames. Native HDR
reads use about three bytes per pixel, not eight-byte RGBA. Thus the earlier
4K-HDR estimate of eight 66 MB frames did not describe the reader's actual
buffers. Eight 8K biplanar frames, and the container decoder's old minimum-four
BGRA reorder queue, still exceeded 256 MiB. Both paths now spill without that
minimum-frame retention. A separate 8K SDR Matroska regression exercises the
container decoder. Raw reversed staging remains unredacted by design; preview,
still export and video export apply source-time overlays from immutable source
provenance. All staged directories remain registered and session-owned.

Native audio-mix volume keys can interpolate into a future freeze's zero gain.
The app-hosted placement test measured RMS 0.007569 in a preceding audible
window; explicit constant-volume intervals prevented that unintended ramp.
Two coherent 0.8-amplitude tones produced preview RMS 1.131371 but export RMS
0.850146 because the export mixer clamps samples. Music preview now uses that
same mixer in a cached float CAF, retaining separate source-format composition
tracks and a 60000 timescale. Rendered-audio tests cover saturation, offset,
fades, freeze silence, reversed frequency placement and final A/V duration.

### Measured reverse cost

Release builds used the same 60-second, 1920×1080, 60 fps, video-only H.264
Matroska inputs before and after the change. FFprobe counted exactly 3600 video
packets in each, with one keyframe or 60 keyframes respectively. The baseline
was the integrated renderer with decode/cache counters; final measurements use
the session-owned public reverse API. `/usr/bin/time -l` wrapped the compiled
Benchmarks executable, excluding compilation. The machine also ran other
worktrees, so wall times are observations under shared load, not latency bounds.

| Source | Renderer | Wall seconds | Decoded frames | Retained pixel cache MB | OS max RSS MB |
| --- | --- | ---: | ---: | ---: | ---: |
| Single keyframe | Before | 713.506 | 406800 | 265.423 | 51.347 |
| Single keyframe | After | 45.056 | 3600 | 8.294 | 68.485 |
| One-second GOP | Before | 28.437 | 7200 | 265.423 | 51.986 |
| One-second GOP | After | 40.890 | 3600 | 8.294 | 69.124 |

OS peak memory footprints were 57.296/57.640 MB before and 76.301/77.710 MB
after, in table order. These process counters do not cover every shared GPU or
codec-service allocation. The retained pixel cache and process RSS measure
different resources. The spill adds compression and disk I/O: this run was
15.8 times faster for a single keyframe but 43.8% slower for normal GOPs. Decode
work became one frame per source frame in both cases; the old single-keyframe
case decoded each GOP 113 times. Lossless spilling avoids another lossy
intermediate and removes GOP-length-dependent repeated decoding. Temporary disk
requirements depend on pixel entropy and can approach uncompressed frame size.
Only the encoded reversed source remains after success; closing removes it.

The `editor.photo` benchmark used a 12 MP HEIC, 960-pixel previews, five warmups
and twenty distinct exposure updates. One blurred redaction measured median
1.669 ms / p95 6.367 ms. One redaction plus 49 text annotations measured median
37.700 ms / p95 65.242 ms. The benchmark checks output dimensions. Original
resolution controls font/stroke minima, while annotation bitmaps remain bounded
by preview dimensions. Max process RSS was 387.318 MB and peak footprint
310.445 MB; this includes the full decoded source and Core Image workspaces.
These are measured samples, not a 60 fps guarantee for fifty annotations.

Reproduce the video inputs with FFmpeg's `testsrc2=size=1920x1080:rate=60:duration=60`,
`libx264 -preset ultrafast -qp 26 -g 36000 -keyint_min 36000 -sc_threshold 0`.
Re-encode that result with `-g 60 -keyint_min 60 -sc_threshold 0` for normal GOPs.
Run `scripts/bench.sh editor.reverse <input.mkv>` or
`scripts/bench.sh editor.photo`. For process memory, first build Release and
wrap `Packages/MacEaseKit/.build/release/Benchmarks` directly with
`/usr/bin/time -l`. The single-keyframe fixture SHA-256 is
`d81a7f22e20c7530e1279018606f0e9ae5301a3e0eb61b21b2b7eaaf8fc96d72`;
the normal-GOP fixture is
`c8453c83acd0c32ede3217c370d84adb336de5b5e26b91b1d17de156b5c64bd4`.

## Bounded editor reads, GOP reverse and native music mixing (2026-11-24)

These findings supersede the whole-selection spill and prepared-music-preview
strategies recorded above. Baseline: `cb33f92`; final engine: `f157039`
(including foundations `d99de8c` and output capacity `03a23ab`). Environment: Apple M5, macOS 27.2.1 (26B131),
Apple Swift 6.4.2, Debug builds. Measurements exclude compilation. Other
worktrees shared the machine; timings are observations rather than latency
bounds.

Native frame timing can be indexed without loading compressed samples.
`AVSampleCursor` timestamps must be mapped through each non-empty track
segment's source/target time mapping. Merely subtracting the first timestamp
is insufficient for general edit lists. Metadata-only indexes matched positive
`outputDuration` / `outputPresentationTimeStamp` reader samples on the existing
open-GOP/VFR and fractional-rate fixtures. Session previews and frame fetches
share indexes by URL; timeline export shares one index per source. Container
indexes also record keyframe checkpoints, so samplers and reverse do not rescan
the full stream at segment boundaries. Container indexing still reads packets
once; it is not a metadata-only container parser.

### Long-timeline index reads and music readiness

The native input was a synthesized 1800-second, 160x120, 10 fps H.264 MP4:
18,000 packets, 23,236,782 file bytes. Its 300 selected segments each kept
0.1 seconds, distributed across the source. One full-frame solid redaction
covered the source. The baseline logged 298 sampler/index constructions for
these 300 segments and 23,047,440 packet payload bytes per construction.

| Measurement | Before | After |
| --- | ---: | ---: |
| 300-segment export, seconds | 131.029 | 7.230 |
| Native full-track packet indexes | 298 | 0 |
| Packet payload bytes read for indexing | 6,868,137,120 | 0 |
| Shared timing indexes per source | None | 1 |
| Music edit 1 to ready-to-play, seconds | 22.493 | 0.092 |
| Music edit 2 to ready-to-play, seconds | 18.909 | 0.010 |
| Music edit 3 to ready-to-play, seconds | 18.363 | 0.010 |
| Peak music staging bytes | 1,382,408,192 | 0 |

The long native source has one-second GOPs. Random-seek and full-export latency
on a long sparse-GOP production recording remain unmeasured; only reverse's
60-second single-keyframe case below exercises that extreme.

The cache regression renders 300 segments with a redaction for both native and
Matroska inputs, counts one index build, and checks redacted pixels. Native
index payload counts are zero; the Matroska index reads its source once.
Baseline counts came from temporary constructor instrumentation, removed from
the final source. These payload counts exclude decoder-internal reads,
container headers, read-ahead and filesystem caching. The process block-input
counter was zero in both runs with warm cache. Total logical decode bytes and
a 3 GB production recording were not measured.

The music case used the full 1800-second timeline and a one-second native CAF
song, with three volume changes. This isolates full-timeline preparation cost;
it does not measure decoding a long compressed song. Readiness means an
`AVPlayerItem` reached `.readyToPlay`, not that a human approved playback.
The final native path inserts music on a separate composition audio track.
The 60,000 composition timescale and separate source-format tracks remain
mandatory. Vorbis/Opus music retains one per-file PCM proxy for the session;
concurrent requests share preparation, and close cancels preparation before
removing its registered directory.

Two coherent 0.8-amplitude tones measured float preview RMS 1.131371 and export
RMS 0.850146 over the stable window. Export clamps each summed sample to
[-1, 1]; clipping the float preview to that range matches export RMS within
0.035. Native float preview defers saturation to playback output, whose gain
can also affect audible clipping. Non-clipping mixes remain matched by the
existing rendered-audio tests across volumes, offsets, source formats, fades,
speed, freeze and reversed audio placement. A saturated mix is intentionally
not claimed to have identical float preview and export samples.

### Reverse decode range and storage

The late-segment source was a synthesized 3600-second, 160x120, 10 fps H.264
Matroska file with 36,000 packets and one-second closed GOPs. The selection
was 3540.2-3540.8 seconds.

| Late selection | Before | After |
| --- | ---: | ---: |
| Reverse seconds | 12.177 | 0.205 |
| Decoded frames | 35,409 | 9 |
| Spill bytes | 201,576 sampled peak | 0 |

The regression uses a separate 60-second Matroska fixture and selects
58.2-58.8 seconds. It compares all six reversed frames against a forward
reference and requires at most 15 decoded frames. A remuxed HEVC open-GOP/VFR
Matroska fixture additionally checks leading B frames, ordering and variable
frame intervals. Keyframe checkpoints resume in decode order; subsequent
leading B frames are not discarded merely because their PTS precedes the
keyframe's PTS.

The following 1920x1080, 60 fps, 60-second H.264 Matroska clips each contain
3600 packets. Single-keyframe and one-second-GOP sources use the generation
commands from the earlier reverse measurements. Retained pixels are measured
by the renderer; RSS and footprint come from `/usr/bin/time -l`. They account
for different resources and do not bound every shared codec/GPU allocation.

| Source | Version | Seconds | Retained pixels MB | Max RSS MB | Peak footprint MB | Peak spill GB | Peak total staging GB |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Single keyframe | Before | 32.165 | 8.294 | 69.124 | 75.613 | 2.521 | 3.325 |
| Single keyframe | After | 22.783 | 3.110 | 54.051 | 47.367 | 1.037 | 1.826 |
| One-second GOP | Before | 37.444 | 8.294 | 69.386 | 79.660 | 2.489 | 3.234 |
| One-second GOP | After | 16.892 | 186.624 | 53.576 | 27.264 | 0 | 0.738 |

The baseline's BGRA frames contain 8,294,400 bytes each: 3600 frames would be
29,859,840,000 uncompressed pixel bytes before LZ4. Thus an 11 GB estimate
understates that old path's worst case. Final native 8-bit biplanar frames
contain 3,110,400 bytes each, or 11,197,440,000 bytes for this selection before
LZ4. Actual compressed spill sizes are in the table, not inferred from entropy.

Both versions decode 3600 frames in these whole-selection cases. The final
renderer keeps a GOP only when it fits the 256 MiB retained-pixel budget.
Native biplanar pixels make a 60-frame 1080p GOP fit. Oversized GOPs spill from
the first frame instead of first filling the cache. Spill reads drain an
individual autorelease pool per restored image: without that boundary an
intermediate run reached about 1.1 GB footprint despite a small retained-frame
counter. The final single-keyframe result above includes that correction.
Only one GOP's spill exists at a time. Staging peaks are sampled every 50 ms;
the renderer additionally records the exact maximum spill length.

Before decoding, reverse estimates the largest GOP's worst-case LZ4 spill,
forward PCM audio, the entire reversed output using uncompressed frame sizes,
and an 8 MiB container allowance. Row alignment, frame overhead and LZ4
expansion are included. It uses filesystem available capacity, not purgeable
capacity advertised for important usage; a small APFS test volume can report
zero important-usage capacity while still having ordinary free space. A typed
`insufficientReverseSpace(requiredBytes:availableBytes:)` error provides English
and Japanese instructions plus formatted needed/available sizes. This is a
conservative estimate and can refuse an operation whose compressed output
would fit. Capacity is a snapshot and cannot reserve space against other
applications. Successful encoded reversed sources remain retained for Undo
until editor close, even after restoring forward playback or deleting segments.

Reproduce with `Benchmarks editor.timeline <long.mp4> export`,
`Benchmarks editor.timeline <long.mp4> music`,
`Benchmarks editor.reverse <hour.mkv> 3540.2 0.6`, and
`Benchmarks editor.reverse <single-or-normal.mkv>` from the package's Debug
products. The long clip repeats the committed `reverse-late-gop.mkv` 30 times
and remuxes to MP4; the hour clip repeats that Matroska result twice. The
open-GOP Matroska regression remuxes `reverse-open-gop-vfr.mp4` without encoding.
All large generated benchmark fixtures were removed after measurement; their
metadata and logs remain in the integration evidence directory.

### Editor tool integration verification (2026-11-24)

A mosaic narrower than one block previously biased its average toward clamped
white border pixels. A 640×480 white canvas, an eight-pixel-wide selection,
and a four-pixel black stripe produced gray values 222, 220, and 222 at full,
half, and quarter preview scale. Such regions now use the selected region's
area average as one block. The pixel regression requires gray within 140–210
for this half-black selection and unchanged pixels immediately outside its
border at all three scales. Normal-width regions retain the box-averaged
pixellation introduced by the editor UI slice.

Editor numeric interactions now create history groups on their first applied
mutation. Source-boundary snaps execute in order, using the current opposite
boundary. Undo and Redo invalidate pending edits before restoring history.
Independent Start and End edits remain separate groups even while snapping.
Native timeline input inherits the SwiftUI editing lock explicitly; disabling
a representable alone does not prevent its AppKit callbacks.

App-hosted checks cover native numeric fields, key events, timeline callbacks,
rendered Box handle hit-testing and transformed resize coordinates, and the
clock's submission callback. Synthetic SwiftUI mouse events did not reach
gesture recognizers reliably in this test harness. End-to-end OS drag and
clock-click gestures remain a manual verification boundary.

## 2026-11-24: Exclusive publication on exFAT and FAT32

**2026-12-12 update.** The [Xcode 27 CI run](https://github.com/TKY-27/MacEase/actions/runs/48340021010)
observed a successful exclusive rename to a free name on FAT32. The filesystem
label alone does not determine support. Check the syscall result and verify
that an occupied destination keeps its bytes when exclusive rename succeeds.

Measured on Apple M5, macOS 27.2.1 (26B131), using disposable disk images
created by hdiutil and mounted under a temporary directory. Both exFAT and
MS-DOS FAT32 returned ENOTSUP (45) for renamex_np with RENAME_EXCL. exFAT
renameatx_np with RENAME_EXCL also returned ENOTSUP. Plain rename succeeded.
An exFAT xattr probe confirmed that plain rename also moves the AppleDouble
sidecar: the named attribute remained readable at the destination. exFAT
reported a stable volume UUID through Foundation's volumeUUIDStringKey.
On FAT32, plain rename atomically replaced both an empty file reservation and
an empty directory reservation. The exFAT integration regressions exercise the
same reservation publication through FileCommitter, including collisions.

The shared publisher first attempts RENAME_EXCL. ENOTSUP or EOPNOTSUPP selects the
fallback: open with O_CREAT | O_EXCL for files and symbolic links, or mkdir
for directories. An occupied name advances collision numbering. The publisher
holds the reservation descriptor, compares device/inode and kind, confirms
emptiness, then uses plain rename over that reservation. Failure cleanup
rechecks identity and emptiness and removes only a matching reservation.
Metadata equality is not required across filesystems; content verification
checks kinds, bytes, directory entries and link targets before publication.

This fallback has a residual race: an uncoordinated process can replace the
empty reservation, or write into its existing inode, after the identity/emptiness
check and before rename. The rename could then overwrite that replacement or
those new bytes. Reservation cleanup likewise
has a check-to-removal interval. Directory reservation acquisition has a
mkdir-to-open interval because mkdir does not return a descriptor. These
limits are accepted for filesystems lacking RENAME_EXCL: an exclusive
reservation rejects ordinary concurrent creators, and NSFileCoordinator and
the naming lock serialize cooperating writers. This narrows ordinary collision
risk compared with a bare existence check followed by rename; it does not
provide a hostile-process atomic no-overwrite guarantee. A crash within the
reservation step can leave an empty reservation; the original remains intact.

Previously, New File and grouped derived publication directly required
RENAME_EXCL, so these paths failed with ENOTSUP on exFAT. Ordinary Derived
publication and different-name Replace used FileManager.moveItem; that API
succeeded in the exFAT platform probe, but its internal implementation and
atomicity were not assumed. Those exclusive publication paths now share the
reservation fallback. Same-name Replace continues to use the existing
clone/copy, trashItem and replaceItemAt sequence. Real exFAT regressions pass
for text conversion in both new-file and same-name Replace modes and New File.
Ordinary Derived (with or without an input read coordination) and different-name
Replace retain their previous FileManager.moveItem behavior for EXDEV when
Foundation supplies staging on another volume. That fallback is separate from
the reservation path; FileManager is never the ENOTSUP fallback. New File and
grouped Derived retain their prior refusal of cross-volume staging.

Cross-volume Move now makes a verified copy and always leaves the source in
place. It records one ordinary Derived entry and a typed warning containing
both paths. Undo trashes an unchanged copy; the original is never involved.
Same-volume Move records the existing Renamed entry and preserves identity.
A missing output, including one beneath a deleted parent or absent volume,
uses the existing skipped/consumed Undo behavior. No volume UUID is added to
FileStamp equality, hashing or history encoding.

Platform copyfile copies sparse content without following symbolic links.
Callbacks report copy progress and check cancellation during writes. Dataless
files and folders are coordinated for hydration before entering the root copy
coordination; no descendant coordination is nested inside it. Staging directories
retain owner write/search permissions and receive no source immutability or
ACLs. After publication, best-effort metadata runs in the normal commit section
before its final stamp and history record. There is no detached finalization or
post-seal history update. Unsupported metadata is logged and dropped.

Real disk-image regressions cover directory publication, concurrent directory
collisions, symbolic-link publication and Undo on exFAT and FAT32. macOS copyfile
can represent symbolic links on both filesystems; the earlier refusal claim was
incorrect. FIFO and Unix sockets are refused before opening their content.
No SMB/NFS mount, real cloud-provider hydration, forced process kill or power
failure was exercised. Recovery proof is a publication/history/relaunch
simulation with both complete copies retained.


### Engine test-image lifecycle

Engine fixtures now share TestDiskImage. Backing folders use
MacEaseTests-Engine-PID-UUID under the system temporary directory, with distinct
short MACEASE filesystem labels. An interprocess flock serializes image
creation with a 90-second acquisition deadline; the APFS capability probe is evaluated once per process. Concurrent
probe creation previously left a newfs_apfs operation waiting beyond a minute.
Each hdiutil command now has a 60-second bound and terminates its own command
on timeout. Timeout, interruption and cleanup failure remain test failures;
only a failed normal APFS creation probe can disable disk-image tests. An
unexpected exFAT/FAT32 failure never becomes a capability skip.

Scope teardown and a registered process-exit hook detach an owned image before
removing its backing folder. Abrupt process death cannot run those hooks.
Before new image creation, the helper identifies older images from the same
Engine family, checks that the encoded owner PID no longer exists, and only
then attempts non-forcing detach after a 15-minute grace period. Active or
new images are preserved. Stale backing files are preserved, as are images
whose detach is refused. A busy image is reported for later cleanup. A stale
root disappearing during inspection is treated as an already-removed fixture.

Real exit regressions verify ordinary exit cleanup, throwing-scope cleanup,
and next-family recovery after _exit skips teardown. Recovery checks native
filesystem device IDs before and after detach, avoiding cached URL volume
properties. A separate test protects an older image with a live owner.
During this redesign, nine older legacy MacEase test-image mounts were
detached without force and their backing files preserved. Two younger mounts
were left untouched. See /tmp/macease-design/test-image-cleanup-3.txt for the
observed inventory; no user, Xcode or simulator images were selected.

## Media analysis and download latency (2026-12-03)

Apple M5, macOS 27.2.1. Compared the bundled runtime from `93ebbdc` with the
rebuilt runtime from ADR 0092. Each process used the engine's yt-dlp arguments,
a fresh working directory, HOME and TMPDIR, its private Python with `-I -B`,
and the same CA, solver and FFmpeg settings. No login, plugins or download cache.
Public timings below are medians of three runs per version, alternating which
version ran first. Results include changing CDN and host load. Files were
removed after verification.

| Public source and selection | Format listing, seconds | Download through decode verification, seconds | Redundant preflight, seconds | Payload, MiB/s | Merge to CLI exit, seconds | Packet count and decode, seconds |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| [MDN flower](https://interactive-examples.mdn.mozilla.net/media/cc0-videos/flower.mp4), original | 1.044 → 0.669 | 2.186 → 0.665 | 1.042 → 0 | 17.0 → 15.3 | No merge | 0.089 → 0.092 |
| [MDN rabbit](https://mdn.github.io/learning-area/html/multimedia-and-embedding/video-and-audio-content/rabbit320.mp4), original | 0.921 → 0.414 | 2.723 → 0.663 | 1.012 → 0 | 21.3 → 23.8 | No merge | 0.053 → 0.056 |
| [Big Buck Bunny](https://www.youtube.com/watch?v=aqz-KE-bpKQ), original at 144p | 4.270 → 5.200 | 11.174 → 10.175 | 4.223 → 0 | 43.3 → 28.9 | 0.248 → 0.221 | 1.810 → 2.067 |

The download column starts after selection. It includes the preflight, transfer
command, packet count and full decode. It excludes UI, file commit and history.
Payload rates use yt-dlp's reported track bytes from its first destination
message to its last byte-progress line. The two direct MP4s had identical
before/after hashes and required no FFmpeg conversion. Their short transfer
intervals make throughput especially sensitive to CDN buffering. Component
medians need not sum to the median of the full operation.

The YouTube result changed with the extractor. The October release failed the
current player's n challenge on all three instrumented runs and returned 53
format records. The November 23 release solved it and returned 61. The same
144p selector chose video 394 in both. Audio changed from 251 to 258, increasing
transferred bytes from 14,841,943 to 35,407,344. Both outputs passed packet
count and full decode. The richer list took longer end to end on this sample.
In separate alternating runs, timing the provider's actual QuickJS call gave
4.794 s to failure and 4.551 s to success, including its temporary script and
process I/O. These timings exclude extraction and HTTP waits.

| Fresh private Python process, median of five | Baseline | Baseline with pre-trim stdlib bytecode reconstructed | Rebuilt |
| --- | ---: | ---: | ---: |
| Interpreter start and exit | 0.014 s | 0.011 s | 0.013 s |
| Import yt-dlp core, inside the interpreter | 0.511 s | 0.267 s | 0.108 s |
| Import YouTube and enumerate extractor classes, incremental | 0.092 s | 0.095 s | 0.023 s |
| Full process including both import phases and exit | 0.647 s | 0.416 s | 0.165 s |

Third-party plugin loading was disabled in both builds. Removing stdlib
bytecode in `d7fb919` made each process recompile its imports. Reinstating
only the historical stdlib cache condition recovered 0.231 s per process on
this host. The new bundle precompiles the hot imports from pinned sources. The
Debug app contained 355 checked-hash bytecode files totaling 9,030,487 bytes.

The page refresh before transfer dates to `d7ab6fa`. The total for a standalone
video was three extractions across Analyze and Download, now two. The later
switch to QuickJS-NG in `97b7c5c` amplified each repeated solve. The
[recorded same-input replay](adr/0074-smaller-bundled-runtimes.md) measured
0.423 s with Node and 2.412 s with the isolated QuickJS CLI. No application
rate cap was added. Four workers fetching a 12-segment local HLS fixture with
75 ms response delay reduced first-to-last segment time from 1.013 s to
0.265 s. The server observed peak concurrency of one and four respectively.
All six files had the same SHA-256. This measures request overlap on native
fragment downloads. Plain HTTPS files use one transfer.

## Join Images and MPF previews (2026-12-07)

On macOS 27.2.1, ImageIO reported one image at primary index zero for
`mpf-preview.jpg`, a two-entry MPF JPEG containing a red 48×48 primary and
a green 16×16 preview. Join drew the red primary at full size.

## PencilKit ink rasterization and the screen colour sampler (2026-12-07)

Apple M5, macOS 27.2.1, Swift 6.4.2, `swiftc -O` scratch probe, macOS SDK 27.2.
Strokes use `PKStrokePoint` with force 1, altitude π/2 and 120 Hz time offsets.
`PKDrawing.image(from:scale:)` is drawn into an sRGB RGBA8 bitmap.

| Check | Result |
| --- | --- |
| 20 mixed pen, marker and pencil strokes, 8 concurrent background renders plus one main-thread render | 1 distinct SHA-256 |
| Stroke at y = 10 in a 100 by 100 drawing | Painted at bitmap row 10 from the top; PencilKit is y-down |
| Black pen, main thread, current appearance dark Aqua, no override | Rendered white (255, 255, 255) |
| Black pen inside `NSAppearance(named: .aqua).performAsCurrentDrawingAppearance` | Rendered black (0, 0, 0) |
| Black pen on a background queue, no override | Rendered black |

| Case | Median ms | p95 ms |
| --- | ---: | ---: |
| 200 strokes of 300 points, 4032 by 3024 drawing, 960 px wide preview | 32.6 | 62.9 |
| Same strokes at full 12 MP | 253.2 | 391.1 |
| Same strokes, Core Graphics round-cap lines, 960 px preview | 93.3 | 150.3 |
| One 300-point pencil stroke at 1600 by 1000 | 27.2 | 52.7 |

PencilKit passes the ink gate: output is deterministic across threads and the
preview cost is below twice the 37.7 ms fifty-annotation median. Ink adapts to
a dark appearance unless rendering forces Aqua, so the engine always does.
One live stroke costs far more than 4 ms per drag event, so the editor draws
the stroke in progress as a vector path and the engine renders it on release.

An accessory-policy process calling `NSColorSampler.show` showed the system
magnifier over other apps' windows within 3 s. No Screen Recording prompt
appeared. The probe could not click, so a completed pick was not observed.
The minimal `NSColorWell` popover was not exercised from the shell.

Rendered width against `PKStrokePoint` size, black ink at scale 1, counting
rows with alpha above one half across a horizontal stroke:

| Point size | Pen | Marker | Pencil |
| ---: | ---: | ---: | ---: |
| 2 | 0 | 0 | 4 |
| 5 | 6 | 2 | 9 |
| 10 | 16 | 4 | 18 |
| 20 | 36 | 10 | 38 |
| 40 | 76 | 20 | 64 |
| 80 | 156 | 41 | 137 |

Pen width is about twice the size minus 4, marker half the size and pencil
1.75 times. Pen ink below size 3 nearly vanishes, so the engine builds each
drawing in a space whose short side is 4000 units and rasterizes it at the
output scale. After that change, `scripts/bench.sh editor.photo` (release,
960 px preview of a 12 MP HEIC, 20 runs) measured 200 strokes of 300 points at
median 41.6 ms / p95 51.6 ms, against 20.4 ms / 23.6 ms for one redaction
plus 49 text items on the same run.

Follow-up, same day, `swift test` debug build. Black ink at opacity 0.5 over
white, large size on a 1000 px canvas, measured at the centre of the stroke:

| Ink | Ink alpha 0.5, linear Core Image blend | Layer alpha 0.5, encoded sRGB blend |
| --- | ---: | ---: |
| Pen | 190 (looks 26 %) | 128 (50 %) |
| Marker | 188 (26 %) | 128 (50 %) |
| Pencil | 0 (ink alpha ignored) | 128 (50 %) |

The live stroke is a SwiftUI path blended in encoded sRGB, so the old render
looked half as strong after release. Annotation layers are now composited in
extended sRGB, and translucent strokes draw opaque ink at layer alpha. Eight
renders of one pencil overlay gave 8 different byte hashes before a fixed
`randomSeed` per overlay identifier and 1 after.

Stroke budget, same day. `scripts/bench.sh editor.photo` (release, 960 px
preview of a 12 MP HEIC, 20 runs) measured 200 strokes of 300 points at median
33.0 ms / p95 34.8 ms and the 100,000-point limit (25 strokes of 4,000) at
median 48.8 ms / p95 49.5 ms. Dropping points within 0.25 view points of the
path at capture kept 65 of 600 points of a drawn circle, 63 of 300 of a smooth
curve and 106 of 240 of a jittery 120 Hz stroke. At the limit, one eraser drag
event took a median 299 ms (debug build, main thread) when it scanned every
point; with each stroke's view bounds computed once per drag (16 ms) it took a
median 7 µs.

## Redaction stage, decoded chroma and drag cost (2026-12-07)

Apple M5, macOS 27.2.1, Swift 6.4.2 scratch probes and `scripts/bench.sh`.

Chroma reach. Two frames differ only in samples under a rectangle (luma
inside it, chroma samples whose 2 × 1 or 2 × 2 footprint lies inside it);
decoded pixels outside the rectangle that differ:

| Source, decoder | Pixels that differ, by distance |
| --- | --- |
| `2vuy` 4:2:2 buffer, Core Image | 0 with odd edges; generated frames need a 1 px margin |
| `420v` 4:2:0 buffer, Core Image, top edge on row 16 | 56 at 1 px (rows and columns next to it) |
| Uncompressed `2vuy` MOV, AVAssetReader 32BGRA | 0 |
| Uncompressed `420v` MOV, AVAssetReader 32BGRA | 45 at 1 px |
| H.264 4:2:2 or 4:2:0 source, 64 × 64, AVAssetReader 32BGRA | 1,900+, up to 24 px: the whole frame |

Decoders tie pixels up to one pixel past a chroma sample to it, and lossy
coding ties every pixel of a frame to every other, so redaction guarantees are
stated on decoded pixels.

Straight alpha. ImageIO decodes an 8-bit RGBA PNG with straight alpha
(`kCGImageAlphaLast`). Drawn into a premultiplied bitmap of the same colour
space, the copy rendered identically at identity, but a 0.25 rad rotation
differed in 3,743 bytes and a 0.7 scale in 1,764 (40 × 30 image): Core Image
resamples the two layouts differently. The photo stage therefore writes
covered pixels into a byte copy in the source's own layout.

Blur. Core Image's Gaussian downsamples large radii, so the solid-replaced
image becomes an intermediate before blur reads it, as the redaction output
does before geometry.

Mask drag, `editor.photo` on a 12 MP HEIC at 960 px, five runs of 20 samples:

| Case | Before median ms (range) | After median ms (range) |
| --- | --- | --- |
| Solid | 8.13 (8.05–8.18) | 8.14 (8.10–11.10) |
| Blur | 9.53 (9.49–9.72) | 9.63 (9.58–13.16) |
| Mosaic | 11.84 (11.76–12.02) | 11.85 (11.60–14.96) |

Copying the exact masked source for the interactive preview cost 78 to 87 ms,
so dragging keeps the stage on the GPU and only settled previews and exports
copy. `editor.timeline` on a 300-segment cut of a 30× `reverse-late-gop.mkv`:
export 4.68 s before, 4.64 s after; first music preview 71.2 ms both.

## Finder Preview Live Text latency (2026-12-07)

On macOS 27.2.1 (26B131), VisionKit's completion log for two failing
app-hosted tests reported 19.761 s for a blank 256 × 256 image (0 characters)
and 23.124 s for a 1600 × 400 invoice (23 characters). Both callbacks
reported successful analysis. The viewer's 350 ms settle delay also counted
toward the tests' 20 s deadline.

A standalone `ImageAnalyzer` request with the same text-only configuration
read “Invoice 2041 is overdue” in 112 ms. A blank image took 14 ms, and the
repeated invoice took 48 ms. The successful standalone run also logged
`checkRichAnalysisAvailability XPC failed`.

During the isolated repetitions, the same standalone invoice probe returned
zero characters in 16 ms. Replaying the failing test's PNG directly and
through the viewer's ImageIO thumbnail options also returned zero characters.
At the matching request times, `mediaanalysisd` logged a TextRecognition
E5RT precompiled compute operation failure (code 13). VisionKit returned
an analysis with no text and no error.

## Photo export and the Metal shader cache (2026-12-07)

Apple M5, macOS 27.2.1 (26B131), Swift 6.4.2. A standalone Swift probe
replayed 200 seeded edits (10199), alternating 16-bit Display P3 PNG and
32-bit float extended-linear sRGB TIFF input. Each pair had identical input
pixels and edit parameters. The job probe used the normal save path. A
second probe captured the materialized masked source, the final Core Image
render, the encoded file and the native samples after ImageIO decoded it.
It excluded row padding and interpreted 16-bit integer and half-float
samples in their native byte order.

For each cold run the process received a fresh Darwin cache directory via
`DIRHELPER_USER_DIR_SUFFIX`. A second launch with the same application
bundle identifier and cache independently confirmed the effect: 31 of 200
overlapping pairs differed on the first launch (85 samples), zero on replay.
Timing both copies to start together sometimes gave two equal cold outputs.
Comparing the first output for each edit across launches caught differences
that a within-pair check missed.

To isolate Metal from other caches, four fresh directories received only
selected files from the probe's own warm `com.apple.metal` cache. Against
the warm reference, an empty directory differed in 61/200 images, copying
only `libraries.*` differed in 61/200, copying only `functions.*` differed
in 61/200, and copying both differed in 0/200. All runs used the same
executable and inputs.

**Exported pairs with different pixels / differing channel samples.** Each
cell covers 200 pairs, half per input depth. The second Core Image process
repeated a 512 × 512 export. CPU load used ten busy workers. GPU load used a
Metal compute kernel independent of Core Image.

| Additional load | Cold, serial | Cold, two jobs | Warm, serial | Warm, two jobs |
| --- | ---: | ---: | ---: | ---: |
| None | 56 / 135 | 36 / 75 | 0 / 0 | 0 / 0 |
| Core Image in another process | 57 / 135 | 41 / 100 | 0 / 0 | 0 / 0 |
| CPU only | 52 / 121 | 22 / 43 | 0 / 0 | 0 / 0 |
| GPU only | 61 / 146 | 40 / 89 | 0 / 0 | 0 / 0 |

The masked source matched the warm reference for all 400 outputs in each
condition. The final Core Image render already contained the differences,
and the encoded files and decoded samples differed. The default cold-to-warm
comparison changed 94 integer channels in 31 images (maximum 13 units)
and 52 half-float channels in 30 images (maximum two representable steps).
The experiment localizes the change to the shader-cache state of the Metal
render. It does not identify which internal shader instructions changed.

**Renderer options.** Each entry is the number of different images out of
200 when replaying the same edit corpus cold and warm, changing one option
at a time. The count refers to native render samples before encoding.

| Variation | Different images |
| --- | --- |
| Default, explicit Metal device, shared context | 61, 61, 60 |
| Software-renderer option, cache intermediates, low priority | 61, 61, 61 |
| Working format RGBAh, RGBAf | 61, 76 |
| Working colour space set to source profile, disabled | 66, 63 |
| Force output RGBA8, RGBA16, RGBAh, RGBAf | 2, 58, 48, 83 |
| Read back with createCGImage, bitmap, IOSurface, 32-row bitmap tiles | 61, 61, 24, 61 |
| Synchronous render task, prepareRender then render and wait | 61, 61 |
| Remove overlays, omit both masked-output intermediates, add a final intermediate | 56, 61, 42 |
| Generic float OpenGL renderer, accelerated OpenGL | 3, 0 |

The Core Image graph trace still reported Metal with the software-renderer
option. Explicit generic float OpenGL also differed within pairs, including
one warm pair with 136 differing samples. Accelerated OpenGL matched itself
on this corpus, but differed from warm Metal in 194 of 200 images. Of
2,170,640 channels, 2,430 changed by more than 1/255 of white, with a maximum
difference of 0.0234375. Large dimensions alone did not reproduce the issue:
ten warmed 1024 × 768 pairs at each depth matched with both full and tiled
readback. An adjusted 1536 × 1024 float fixture also matched across launches
for both readbacks (6,291,456 samples per comparison).

**Redaction controls.** For seed 10101, each input pair differed only within
the covered source samples or in the order of samples within a mosaic block.
All 40 materialized masked sources matched byte for byte. The independently
rendered covered-content variants matched across all 40 cold/cold and all
40 warm/warm pairs. Comparing across cache states gave ten integer and ten
half-float differences. Rendering the *same* source twice reproduced all 20
at the same positions and values. The video property also reproduced two
changed bytes on a repeated identical 72 × 72 4:2:2 frame (10103, case 1).
The photo property compares materialized masked sources byte for byte before
any warm-up. Both photo and frame properties render each edit once before
comparing the two outputs exactly.

For seed 10102, the eight pairs per depth supplied 80,192 far channel
samples each, outside the existing resampling margin. Across cache states,
9 or 16 integer channels differed depending on which image was rendered
cold. Two half-float channels differed in either direction. Every change
was one native sample step. All 8-bit RGB, grayscale and alpha samples
matched. This bound applies to these far-pixel fixtures.

**Export cost.** Optimized standalone Swift, five renders including ImageIO
TIFF encoding, 4000 × 3000 and 8000 × 6000 float sources. The measurements
exclude input generation and file-system commit. Times are median
milliseconds (minimum–maximum).

| Renderer and edit | 12 MP | 48 MP |
| --- | ---: | ---: |
| Metal, basic edit | 144.8 (116.2–159.3) | 770.7 (543.0–841.9) |
| Software option, still Metal, basic edit | 127.9 (119.1–169.1) | 512.4 (447.1–685.7) |
| Generic float OpenGL, basic edit | 867.2 (780.2–1108.3) | 4024.0 (3897.3–5038.5) |
| Accelerated OpenGL, basic edit | 146.7 (140.6–192.3) | 668.2 (525.9–922.0) |
| Metal, colour effect, noise reduction and sharpening | 182.2 (177.7–223.7) | 952.8 (924.5–1140.9) |
| Accelerated OpenGL, same adjusted edit | 227.7 (170.9–264.0) | 925.4 (737.0–1063.5) |

The 25% higher 12 MP adjusted-export median and the colour differences rule
out switching to accelerated OpenGL. ADR 0107 retains the existing renderer.

**Interactive benchmark.** Five runs of `scripts/bench.sh editor.photo`
before and after the test changes, median of the five reported medians in
milliseconds (minimum–maximum). These runs exercise preview and mask drag.
The implementation used by both series was identical.

| Preview | Before | After |
| --- | ---: | ---: |
| 1 overlay | 1.06 (1.00–1.23) | 1.18 (0.94–1.51) |
| 50 overlays | 17.66 (16.03–20.10) | 17.38 (16.41–18.17) |
| 200 × 300 stroke points | 39.09 (36.01–42.01) | 39.93 (38.50–46.43) |
| 25 × 4000 stroke points | 54.92 (51.92–70.40) | 57.19 (53.22–59.16) |
| Mosaic drag | 15.64 (14.60–20.34) | 15.20 (14.72–17.35) |
| Blur drag | 13.71 (12.57–18.18) | 13.47 (12.86–15.58) |
| Solid drag | 11.77 (8.62–13.79) | 11.65 (11.25–13.88) |

**Concurrent suite verification.** Two independent Swift Testing processes
ran the same six suites simultaneously, each in a fresh cache directory,
for 20 consecutive rounds. All 40 processes reported 69 tests passed with
zero skips or issues (2,760 executions). Running the built test bundle
directly allowed both processes to start without waiting for SwiftPM's
package build lock. From the worktree root, each process ran the command
below with a unique suffix in `DIRHELPER_USER_DIR_SUFFIX`.

```sh
export MACEASE_MEDIA_TOOLS="$PWD/Vendor/build/media-tools/bin"
export DYLD_FRAMEWORK_PATH="$(xcode-select -p)/Platforms/MacOSX.platform/Developer/Library/Frameworks"
export DYLD_LIBRARY_PATH="$(xcode-select -p)/Platforms/MacOSX.platform/Developer/usr/lib"
toolchain=$(dirname "$(dirname "$(xcrun --find swift)")")
bundle="$PWD/Packages/MacEaseKit/.build/debug/EngineTests.xctest/Contents/MacOS/EngineTests"
suites='RedactionPropertyTests|EditOverlaysTests|EditStrokesTests|MediaEditorTests|MaskedOutputCanaryTests|MaskedMetadataPropertyTests'
"$toolchain/libexec/swift/pm/swiftpm-testing-helper" --test-bundle-path "$bundle" --no-parallel --filter "$suites" "$bundle" --testing-library swift-testing
```


## 2026-12-07 — MP4 faststart writes in place

Bundled FFmpeg stream-copied a three-minute 1920×1080 H.264/AAC fixture
with `-movflags +faststart` on local APFS. Sampling stat every 2 ms from
the “Starting second pass” diagnostic to exit took 44 ms. The file stayed
at 329,385,192 bytes across 16 distinct modification timestamps, then
finished at 329,492,204 bytes. Size alone missed the in-place rewrite.
