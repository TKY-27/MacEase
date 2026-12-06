# Engine test fixtures

Generated with FFmpeg 9 from its synthetic sources:

```sh
ffmpeg -f lavfi -i testsrc=size=160x96:rate=24 -f lavfi -i sine=frequency=440:sample_rate=48000 -t 2 -c:v h264_videotoolbox -b:v 300k -g 12 -c:a aac -b:a 64k -ac 2 -movflags +faststart ffmpeg-h264-aac.mp4
ffmpeg -display_rotation 90 -i ffmpeg-h264-aac.mp4 -c copy ffmpeg-rotated.mov
```

The HDR video fixtures are 64×48, 24-frame x265 Main 10 clips with B-frames,
so FFmpeg writes an edit list. Eight gray bars of 8 pixels use 10-bit luma
codes 96 + 80 × bar, plus 12 on odd frames. The PQ clip carries mastering
display and content light level SEI. Generated with FFmpeg 9.0.2:

```sh
SRC="nullsrc=s=64x48:r=24:d=1,format=yuv420p10le,geq=lum='96+80*trunc(X/8)+12*mod(N\,2)':cb=512:cr=512"
ffmpeg -f lavfi -i "$SRC" -c:v libx265 -tag:v hvc1 -crf 4 -x265-params "info=0:colorprim=bt2020:transfer=arib-std-b67:colormatrix=bt2020nc" -color_primaries bt2020 -color_trc arib-std-b67 -colorspace bt2020nc -fflags +bitexact -flags:v +bitexact x265-hlg.mov
ffmpeg -f lavfi -i "$SRC" -c:v libx265 -tag:v hvc1 -crf 4 -x265-params "info=0:colorprim=bt2020:transfer=smpte2084:colormatrix=bt2020nc:hdr10=1:master-display=G(13250,34500)B(7500,3000)R(34000,16000)WP(15635,16450)L(10000000,1):max-cll=1000,400" -color_primaries bt2020 -color_trc smpte2084 -colorspace bt2020nc -fflags +bitexact -flags:v +bitexact x265-pq.mp4
```

## Empty H.264 tail fixture

`h264-empty-nal-tail.mp4` derives from `ffmpeg-h264-aac.mp4` through a packet-copy
remux with `filter_units=remove_types=0`, followed by one independently inserted eight-byte sample:
`00 00 00 04 00 00 00 00`. The video sample table gains one size-8 sample,
one single-sample chunk at the end of `mdat`, and one duration-1 timing entry.
The valid 48 video and 95 audio packets retain the remuxed fixture's hashes
and timestamps. The regression test fixes the SHA-256 of their sorted
ffprobe CSV packet signatures, including stream, PTS, DTS, duration, size,
payload hash and audio priming metadata.
This models the invalid type-0 tail observed in a public TikTok download.

SHA-256: `a0a7d920fa80c8b091397fef9f479749a2f8d4525f68101f2e07ad19f4bb5d3a`.

## HE-AAC fixture

`ffmpeg-h264-heaac.mp4` keeps the video of `ffmpeg-h264-aac.mp4` and replaces its
audio with a 2-second HE-AAC stereo track: 440 Hz left, 660 Hz right, 44.1 kHz.
Its track description reports the 22.05 kHz core rate, reproducing TikTok
downloads. Generated with FFmpeg 9 and AudioToolbox:

```sh
ffmpeg -f lavfi -i "sine=frequency=440:sample_rate=44100:duration=2" -f lavfi -i "sine=frequency=660:sample_rate=44100:duration=2" -filter_complex "[0][1]amerge=inputs=2,volume=0.5[a]" -map "[a]" -c:a pcm_s16le tone.wav
afconvert -f m4af -d aach -b 48000 tone.wav heaac.m4a
ffmpeg -i ffmpeg-h264-aac.mp4 -i heaac.m4a -map 0:v -map 1:a -c copy -movflags +faststart ffmpeg-h264-heaac.mp4
```

`ffmpeg-h264-heaac-v2.mp4` muxes the same tone as HE-AAC v2 (`afconvert -d aacp -b 32000`).
Its description reports 22.05 kHz mono; parametric stereo decodes to 44.1 kHz stereo.

## Fractional seek fixtures

`seek-30.mov` and `seek-30000_1001.mov` contain six individually identifiable
H.264 keyframes and mono 30 kHz PCM. Each video frame spans exactly 1000 or
1001 audio samples. The first and second cuts round in opposite directions
when expressed in nanoseconds.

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

## Join photo fixtures

- `mpf-preview.jpg` combines a red 48×48 JPEG and a green 16×16 JPEG.
  Its big-endian MP Index identifies the first as the representative baseline
  primary image and the second as a large thumbnail (MP type 0x010001).
- `opaque-mif1.heif` contains one opaque, lossy HEVC image from ImageIO.
  Its general `mif1` branding makes ImageIO identify it as `public.heif`.
- The three 2×1 `join-*.png` files use 8-bit grayscale, a two-color RGB
  palette and 16-bit RGB, respectively. They contain no ancillary chunks.
