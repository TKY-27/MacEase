# Format & Container Test Fixtures

Small synthetic audio and video containers used by `FormatsTests` (`Packages/MacEaseKit/Tests/FormatsTests`). Everything is generated from FFmpeg 9 synthetic sources (`testsrc`, `sine`, `color`) so no third-party media is redistributed.

## Regenerating Fixtures

Run from this directory (temporary `sub.srt` and `cover.png` inputs are created and cleaned up inline):

```sh
cat > sub.srt <<'EOF'
1
00:00:00,000 --> 00:00:01,000
Hello

2
00:00:01,000 --> 00:00:02,000
World
EOF

# AVI, FLV, and Matroska with subtitles
ffmpeg -f lavfi -i testsrc=size=96x64:rate=10 -f lavfi -i sine=frequency=440:sample_rate=8000 -t 1 -c:v mjpeg -q:v 8 -c:a pcm_s16le ffmpeg-mjpeg-pcm.avi
ffmpeg -f lavfi -i testsrc=size=96x64:rate=10 -f lavfi -i sine=frequency=440:sample_rate=48000 -t 2 -c:v mpeg4 -g 5 -q:v 8 -c:a ac3 -b:a 64k ffmpeg-mpeg4-ac3.avi
ffmpeg -f lavfi -i testsrc=size=96x64:rate=10 -f lavfi -i sine=frequency=440:sample_rate=44100 -t 2 -c:v h264_videotoolbox -b:v 200k -g 5 -c:a aac -b:a 64k -ac 2 ffmpeg-h264-aac.flv
ffmpeg -f lavfi -i testsrc=size=96x64:rate=30000/1001 -f lavfi -i sine=frequency=440:sample_rate=48000 -i sub.srt -t 2 -map 0 -map 1 -map 2 -c:v mpeg4 -g 10 -q:v 8 -c:a ac3 -b:a 64k -c:s srt ffmpeg-mpeg4-ac3-srt.mkv
rm -f sub.srt

# Tagged Ogg Vorbis, Opus, FLAC (with attached cover art), multi-track MKA, and 5.1 AAC
ffmpeg -f lavfi -i sine=frequency=440:sample_rate=44100 -t 1 -ac 2 -c:a vorbis -strict -2 -q:a 2 -metadata title=Fixture -metadata artist=FFmpeg -metadata album=Tests ffmpeg-vorbis.ogg
ffmpeg -f lavfi -i sine=frequency=440:sample_rate=48000 -t 1 -ac 2 -c:a libopus -b:a 24k -metadata title=Fixture -metadata artist=FFmpeg -metadata album=Tests ffmpeg-opus.opus
ffmpeg -f lavfi -i color=red:s=8x8 -frames:v 1 cover.png
ffmpeg -f lavfi -i sine=frequency=440:sample_rate=44100 -i cover.png -t 1 -map 0 -map 1 -c:a flac -c:v copy -disposition:v attached_pic -metadata title=Fixture -metadata artist=FFmpeg -metadata album=Tests ffmpeg-flac.flac
rm -f cover.png
ffmpeg -f lavfi -i sine=frequency=440:sample_rate=16000 -f lavfi -i sine=frequency=440:sample_rate=44100 -t 0.5 -map 0 -map 1 -c:a:0 flac -c:a:1 libmp3lame -b:a:1 64k ffmpeg-flac-mp3.mka
ffmpeg -f lavfi -i sine=frequency=1000:sample_rate=48000 -af "pan=5.1|FC=c0" -t 0.5 -c:a aac -b:a 96k ffmpeg-aac-51-center.m4a

# AV1 in Matroska and Annex B H.264 in AVI
ffmpeg -f lavfi -i testsrc=size=96x64:rate=10 -t 1 -pix_fmt yuv420p -c:v libsvtav1 -preset 12 -crf 50 -g 5 ffmpeg-av1.mkv
ffmpeg -f lavfi -i testsrc=size=96x64:rate=10 -t 1 -c:v h264_videotoolbox -b:v 200k -g 5 ffmpeg-h264.avi
```
