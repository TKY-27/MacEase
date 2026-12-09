# Offline Audio Enhancement (`ai-audio`)

**Enhance Audio…** runs native `sherpa-onnx` `2.0.1` executables linked against ONNX Runtime `1.28.2` completely offline on CPU. No Python, TensorFlow, Apple Intelligence, or runtime model downloads are involved. MacEase's own source remains MIT licensed while bundled models and binaries retain their upstream licenses (see `SPEC.md` section 24.3).

## Modes & Engine Contract

`AudioEnhancement` (`Packages/MacEaseKit/Sources/Engine/Operations/Enhancement/AudioEnhancement.swift`) validates inputs, checks for unpreserved extra streams or chapters (`AudioEnhancement.streamOmission(for:)` / [ADR 0075](adr/0075-stream-omission-consent.md)), and opens non-native formats through the verified staged FFmpeg fallback when needed ([ADR 0082](adr/0082-staged-ffmpeg-decode-fallback.md)):

| Mode | Input limit | Model & processing | Output files (always Derived) |
| --- | --- | --- | --- |
| **Clean Speech** (`speech`) | Up to 10 min (600 s); mono or stereo | Downmixes stereo to mono (disclosed in the panel), runs **GTCRN** | `<stem>-cleaned-speech.wav` (16 kHz mono) |
| **Vocals & Instrumental** (`stems`) | Up to 5 min (300 s); mono or stereo | Runs **Spleeter 2stems** | `<stem>-vocals.wav` & `<stem>-instrumental.wav` (44.1 kHz stereo) |

- **Bounded memory**: Inference runs single-threaded (`--num-threads=1`) in **10-second chunks** with 1 second of context on each side plus 2,048 frames of tail padding so the CLI's STFT grid never truncates the end of a track.
- **Precision & metadata**: Bundled `ffmpeg` prepares 16-bit PCM chunks for the native CLIs, and `AVAudioFile` assembles the exact source frame count into 32-bit float WAV containers using an 8,192-frame buffer (the float container does not restore precision discarded by the 16-bit CLI stage). Originals stay untouched and tags are not copied.
- **Explicit failures**: Multichannel (>2 ch) audio, unknown or over-limit duration, and missing runtime files fail clearly instead of guessing.

## Build & Packaging

Run on arm64 macOS with Python 3.11 (`MACEASE_AI_BUILD_PYTHON` overrides the build interpreter):

```sh
scripts/build-ai-audio.sh
```

- Verifies every download against `Vendor/ai-audio.lock` and uses a private build-only venv (`onnx==1.17.0`, `numpy==1.26.4`, `protobuf==7.36.2` — none shipped in the app).
- Writes `Vendor/build/ai-audio`, packaged at `Contents/Resources/ai-audio` with its `bin/` (`sherpa-onnx-offline-denoiser`, `sherpa-onnx-offline-source-separation`) and `lib/` (`libonnxruntime.dylib`, the sole non-system dylib) layout intact, plus licenses, `manifest.json` (pre-signing SHA-256 inventory), `spleeter-verified.json`, and `sources/eigen-5.0.1.tar.gz` (required for Eigen's MPL-2.0 headers).

## Models, Provenance & Verifications

| Component | License & pinned provenance |
| --- | --- |
| **sherpa-onnx 2.0.1** | [Apache-2.0, commit `af2d8d81`](https://github.com/k2-fsa/sherpa-onnx/tree/af2d8d81dbfa61c4cea4c568da78f3982edca005); archive `18,663,994` B, SHA-256 `4fcc6c77c8d8d2e2f04cfdc17c6fd224c01469b78529370eb9d8e0e5ec97ac79` (GitHub asset `678782072`) |
| **ONNX Runtime 1.28.2** | MIT; dylib shipped inside the pinned sherpa archive, accompanied by full `ThirdPartyNotices.txt` (see note below) |
| **GTCRN** | MIT ([explicit weight & commercial grant in issue #104](https://github.com/Xiaobin-Rong/gtcrn/issues/104)); `535,638` B, SHA-256 `e77603ac0c23dac3227dd2d7135b3a585cbee2679048aecfa886657d3ae1b534` |
| **Spleeter 2stems (FP32)** | MIT ([Deezer JOSS paper, p. 3](https://joss.theoj.org/papers/10.21105/joss.02154.pdf)); release asset `257363376`, `74,682,545` B, SHA-256 `e26401d9c1801f43c0229731d78d32c2e80085e3aceedeb25f29d2de5fa68ca2` |
| **Static libraries** | Notices bundled for `kaldi-native-fbank`, `kaldi-decoder`, `simple-sentencepiece`, `utf8proc`, `nlohmann/json`, `Eigen 5.0.1` (with MPL-2.0 source tarball), and `KISS FFT` |

### Spleeter Checkpoint Verification & Sample-Rate Metadata Fix

- **Why FP32 + independent checkpoint verification**: Upstream's FP16 archive fails standard ONNX node-order validation, and upstream's `checksum.txt` lists a stale hash (`69b43d35…`) that does not match the published FP32 asset (`e26401d9…`). To prove integrity without installing TensorFlow, the build parses Deezer's original `v1.4.0` `2stems.tar.gz` (`f3a90b39…`) TensorBundle directly ([LevelDB table format](https://github.com/google/leveldb/blob/main/doc/table_format.md) + [`BundleEntryProto`](https://github.com/tensorflow/tensorflow/blob/v2.21.0/tensorflow/core/protobuf/tensor_bundle.proto)) and verifies that all 70 parameter/state arrays per stem match the ONNX weights bit-for-bit.
- **Metadata repair**: Deezer's config (`44,100 Hz`, FFT `4096`, hop `1024`, `512 × 1024` grid) matches the ONNX graph dimensions, whereas the ONNX metadata field mistakenly says `sample_rate=41000`. The build patches only that metadata field to `44100` (leaving all weights and graph nodes untouched) and validates decoded `440/880 Hz` reference tones before writing `spleeter-verified.json`.

### ONNX Runtime 1.28.2 License Document Source

As audited on `2026-11-24` (recorded in [spikes.md](spikes.md#onnx-runtime-document-availability-2026-11-24)), upstream GitHub `v1.28.2` tag/archive URLs and standard `onnxruntime` PyPI `1.28.2` endpoints returned HTTP 404. Because MIT requires preserving copyright and permission notices, the build reads *only* `onnxruntime/LICENSE` and `onnxruntime/ThirdPartyNotices.txt` from Microsoft's immutable [`onnxruntime-windowsml 1.28.2.202609030142` wheel](https://pypi.org/project/onnxruntime-windowsml/1.28.2.202609030142/) (`26,167,729` B, SHA-256 `95f4b53d…`, never installed or executed; zero Windows code is copied), verifies their raw hashes, normalizes `CRLF → LF`, and checks the normalized pins:

| Shipped document | Bytes | SHA-256 (LF-normalized) |
| --- | ---: | --- |
| `onnxruntime-LICENSE.txt` | 1,073 | `2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c` |
| `onnxruntime-ThirdPartyNotices.txt` | 325,054 | `0e07b95f3a8d6230037707c5c4a2b554d12c4cb67369669ac255635528ffcee2` |

`Vendor/ai-audio.lock` records `source: null` alongside `upstreamSource` so the binary wheel is never misrepresented as corresponding source. Re-verify upstream tag provenance before changing these pins if the GitHub tag returns.

## Focused Verification

```sh
MACEASE_MEDIA_TOOLS="$PWD/Vendor/build/media-tools/bin" \
  swift test --package-path Packages/MacEaseKit --filter AudioEnhancementTests
```

Runs real `sherpa-onnx` and `ffmpeg` subprocesses across segment boundaries, checks decoded sample rates, frame counts, stereo tone peaks, duration limits, cancellation, and staging cleanup.
