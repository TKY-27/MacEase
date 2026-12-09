# Local 2× Image Upscaler (`Swin2SR`)

**Upscale Photo…** runs the [Swin2SR classical SR ×2 model](https://huggingface.co/caidas/swin2SR-classical-sr-x2-64) (revision `cee1c923c6a37361c6e5650b65dcf4be821e5d52`, Apache-2.0) locally through Core ML on macOS 26+. No Python runtime, PyTorch, Transformers code, or network access is used at inference time, and MacEase's own source remains MIT licensed.

## Build & Core ML Conversion

```sh
scripts/build-upscaler.sh
```

- Uses `MACEASE_UPSCALER_BUILD_PYTHON` (defaults to `python3.11`) to set up an isolated build-only virtual environment in `Vendor/build/upscaler-work` pinned to the exact `pip freeze` in `Vendor/upscaler.lock` (including `torch==2.9.1`, `transformers==4.57.6`, and `coremltools==9.0`).
- Verifies SHA-256 digests for the model card, configs, 48,460,660-byte weights, and canonical [Apache License 2.0 text](https://www.apache.org/licenses/LICENSE-2.0.txt) (fetched because the upstream repository omits a standalone license file).
- Traces a fixed `64×64` RGB tile, converts it to a Core ML program, checks numerical agreement against PyTorch on a seeded tile (observed 8-bit mean absolute channel difference `0.000122`, max difference `1` — a conversion check, not a perceptual quality claim), and compiles `Vendor/build/upscaler/Swin2SR.mlmodelc` (~51 MiB).
- Reuses verified builds automatically via its stamp and hash manifest. To force reconversion after the build environment exists, run `Vendor/build/upscaler-work/venv/bin/python -I -B scripts/build-upscaler.py --force`.

Packaging copies `Swin2SR.mlmodelc`, `MODEL_CARD.md`, and `LICENSE-2.0.txt` into `Contents/Resources/upscaler/` and appends them to `THIRD_PARTY_NOTICES.txt`. Package callers can also supply a custom compiled model path via `ImageEnhancement(modelURL:)`.

## Engine Behavior & Limits

`ImageEnhancement` (`Packages/MacEaseKit/Sources/Engine/Operations/Enhancement/ImageEnhancement.swift`) enforces a tight, predictable scope:

- **Accepted input**: One single-frame, single-page, opaque, 8-bit SDR still image of at most **1,000,000 pixels** (producing up to 4,000,000 output pixels). Animated, multipage, HDR, transparent, >8-bit, or oversized images are rejected explicitly — never implicitly downscaled or flattened.
- **Tiled execution**: Converts pixels to sRGB, runs overlapping `64×64` tiles (keeping the central `48×48` core with an 8-pixel halo on each side), checks cancellation between tiles, and commits a new `<stem>-2x.png` beside the untouched original.
- **Expectation setting**: Super-resolution synthesizes plausible pixels; it cannot recover ground-truth detail or prove image authenticity.

## Measured Cost

On an Apple M5 (24 GB RAM), upscaling a `640×480` image took **47.27 s** and a `1000×1000` (1 MP) image took **134.42 s** (peaking at **1.33 GB** RSS / ~641 MB physical footprint). These single-machine measurements motivate the 1 MP cap rather than promising a specific speed on other Macs.
