# Engine Test Fixtures

Small synthetic media and archive generators used by `EngineTests` (`Packages/MacEaseKit/Tests/EngineTests`). All media clips are generated from synthetic patterns and tones so no third-party copyrighted media is redistributed.

## Basic & Rotated H.264 / AAC

Generated with FFmpeg 9:

```sh
ffmpeg -f lavfi -i testsrc=size=160x96:rate=24 -f lavfi -i sine=frequency=440:sample_rate=48000 \
  -t 2 -c:v h264_videotoolbox -b:v 300k -g 12 -c:a aac -b:a 64k -ac 2 -movflags +faststart ffmpeg-h264-aac.mp4
ffmpeg -display_rotation 90 -i ffmpeg-h264-aac.mp4 -c copy ffmpeg-rotated.mov
```

## HDR Video & Gain-Map Still Fixtures

- **`x265-hlg.mov` & `x265-pq.mp4`**: `64×48`, 24-frame x265 Main 10 clips with B-frames (producing an MP4/MOV edit list) and eight 8-px gray bars using 10-bit luma codes `96 + 80 × bar` (+12 on odd frames). The PQ clip carries Mastering Display and Content Light Level SEI:

  ```sh
  SRC="nullsrc=s=64x48:r=24:d=1,format=yuv420p10le,geq=lum='96+80*trunc(X/8)+12*mod(N\,2)':cb=512:cr=512"
  ffmpeg -f lavfi -i "$SRC" -c:v libx265 -tag:v hvc1 -crf 4 \
    -x265-params "info=0:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc" \
    -color_primaries bt2020 -color_trc arib-std-b67 -colorspace bt2020nc -fflags +bitexact -flags:v +bitexact x265-hlg.mov
  ffmpeg -f lavfi -i "$SRC" -c:v libx265 -tag:v hvc1 -crf 4 \
    -x265-params "info=0:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:hdr10=1:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400" \
    -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc -fflags +bitexact -flags:v +bitexact x265-pq.mp4
  ```

- **`negative-iso-gain-map.jpg`**: Synthetic JPEG carrying an ISO 21496-1 auxiliary gain map whose `GainMapMin` is negative (`-0.000131`), testing signed calibration preservation and tone-map fallback (`ImageSDRTests`).

## Audio Layout & HE-AAC Fixtures

- **`ffmpeg-aac-40-center.m4a`**: 1-second 48 kHz center-surround 4.0 AAC clip (`channel_layout=4.0`) verifying typed speaker-layout guards (`AudioTests`, ADR 0010):

  ```sh
  ffmpeg -f lavfi -i 'aevalsrc=0|0|0.2*sin(2*PI*440*t)|0:s=48000:d=1:channel_layout=4.0' \
    -c:a aac -b:a 384k ffmpeg-aac-40-center.m4a
  ```

- **`ffmpeg-h264-heaac.mp4` & `ffmpeg-h264-heaac-v2.mp4`**: Video from `ffmpeg-h264-aac.mp4` muxed with 2-second HE-AAC (`aach`, 440 Hz L / 660 Hz R, 22.05 kHz core → 44.1 kHz SBR stereo) and HE-AAC v2 (`aacp`, 22.05 kHz mono core → 44.1 kHz parametric stereo):

  ```sh
  ffmpeg -f lavfi -i "sine=frequency=440:sample_rate=44100:duration=2" \
    -f lavfi -i "sine=frequency=660:sample_rate=44100:duration=2" \
    -filter_complex "[0][1]amerge=inputs=2,volume=0.5[a]" -map "[a]" -c:a pcm_s16le tone.wav
  afconvert -f m4af -d aach -b 48000 tone.wav heaac.m4a
  ffmpeg -i ffmpeg-h264-aac.mp4 -i heaac.m4a -map 0:v -map 1:a -c copy -movflags +faststart ffmpeg-h264-heaac.mp4
  ```

## Empty H.264 Tail Repair Fixture

- **`h264-empty-nal-tail.mp4`** (SHA-256 `a0a7d920fa80c8b091397fef9f479749a2f8d4525f68101f2e07ad19f4bb5d3a`): Packet-copy remux of `ffmpeg-h264-aac.mp4` (`filter_units=remove_types=0`) with one trailing 8-byte invalid type-0 NAL sample (`00 00 00 04 00 00 00 00`) appended to `mdat`, modeling malformed TikTok download tails while keeping all 48 video and 95 audio packet hashes and timestamps intact.

## Editor Seeking, Preview & Reverse Fixtures

- **`seek-30.mov` & `seek-30000_1001.mov`**: Six individually identifiable `32×32` H.264 keyframes with 30 kHz mono PCM where cuts round in opposite nanosecond directions:

  ```sh
  for name in 30 30000_1001; do
      case "$name" in
          30) rate=30; duration=0.2 ;;
          30000_1001) rate=30000/1001; duration=0.2002 ;;
      esac
      ffmpeg -f lavfi -i "nullsrc=s=32x32:r=$rate,geq=lum='20+25*N':cb=128:cr=128" \
          -f lavfi -i "aevalsrc='0.8*sin(2*PI*337*t)':s=30000" -t "$duration" \
          -c:v libx264 -preset ultrafast -g 1 -threads:v 1 -pix_fmt yuv420p \
          -video_track_timescale 30000 -c:a pcm_s16le "seek-$name.mov"
  done
  ```

- **`preview-23976.mp4` & `preview-vfr-hold.mkv`**: `23.976` (`24000/1001`) fractional frame-boundary MP4 and variable-frame-rate Matroska hold clip used to verify nanosecond redaction and preview frame selection (`VideoReverseSafetyTests`, `VideoEditorEfficiencyTests`).
- **`reverse-open-gop-vfr.mp4` & `reverse-open-gop-vfr.mkv`**: HEVC open-GOP variable-frame-rate clips with leading B-frames and edit-list offsets (and its lossless MKV remux) testing display-order frame indexing during segment reversal (`docs/spikes.md`, 2026-11-24).
- **`reverse-late-gop.mkv`**: Multi-GOP Matroska clip testing bounded index reads and reverse seek range decoding.
- **`reverse-8k-pq.mp4` & `reverse-8k-sdr.mkv`**: 4-frame `7680×4320` (8K) PQ HDR MP4 and SDR MKV clips testing LZ4 frame-spill memory bounds (`ReversedFrameSpill.maximumBufferedBytes`).
- **`reverse-timecode.mov`**: MOV carrying a `tmcd` timecode track to verify per-source stream-omission consent before segment reversal.

## Join Images Fixtures

- **`mpf-preview.jpg`**: Multi-Picture Format JPEG pairing a red `48×48` primary image with a green `16×16` MP thumbnail (`0x010001`) so Join Images ignores secondary previews.
- **`opaque-mif1.heif`**: Opaque lossy HEVC image branded `mif1` (`public.heif`).
- **`join-gray.png`, `join-indexed.png`, `join-rgb16.png`**: Minimal `2×1` 8-bit grayscale, 2-color indexed RGB, and 16-bit RGB PNGs without ancillary chunks.

## Archive Helper Scripts

- **`legacy-archive-fixtures.py` & `review-archive-fixtures.py`**: Python generators invoked at test time (`ArchiveExtractionRoutingTests`, `ArchiveReviewRegressionTests`) to synthesize CP932, CP437, UTF-8, ZipCrypto, WinZip AES, symlink, case-collision, and Unicode-normalization ZIP/TAR archives on the fly.
