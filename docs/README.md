# MacEase Documentation

Welcome! This directory holds both user-facing guides and the engineering records that keep MacEase predictable, safe with user files, and easy to maintain.

## Where to Start

| Document | Audience | What's inside |
| --- | --- | --- |
| **[guide.md](guide.md)** | Users & contributors | Everyday usage, Finder Preview, photo & video editors, supported conversion formats, settings, and FAQ |
| **[SPEC.md](SPEC.md)** | Contributors | Single source of truth for product behavior, architecture, file-commit safety, and acceptance criteria |
| **[adr/README.md](adr/README.md)** | Contributors | Index of Architecture Decision Records (ADRs 0001–0109) explaining *why* decisions were made |
| **[../CONTRIBUTING.md](../CONTRIBUTING.md)** | Contributors | Development setup, `make` targets, code style, testing rules, and release workflow |
| **[../SECURITY.md](../SECURITY.md)** | Everyone | Vulnerability reporting, self-signed release verification, and Hardened Runtime boundaries |

## Bundled Runtimes & Helpers

MacEase's core app and `MacEaseKit` package are MIT licensed. A few features run isolated helper executables or bundled Core ML / ONNX models with strict process and licensing boundaries:

- **[media-tools.md](media-tools.md)** — Private Python runtime, `yt-dlp`, `gallery-dl`, solver-only QuickJS-NG, isolated LGPL `ffmpeg`/`ffprobe` + LAME, and how to rebuild from the companion source archive.
- **[ai-audio.md](ai-audio.md)** — Offline speech cleanup (GTCRN) and stem separation (Spleeter) via `sherpa-onnx` and ONNX Runtime, including checkpoint verification and license provenance.
- **[upscaler.md](upscaler.md)** — Local 2× photo super-resolution (`Swin2SR` compiled to Core ML) and tiled inference limits.
- **[encryption.md](encryption.md)** — Passphrase file protection (`macease-age` Go helper) compatible with the standard `age` v1 scrypt format.

## Engineering Measurements & Release Records

- **[spikes.md](spikes.md)** — Measured macOS framework behavior, performance benchmarks, edge-case experiments, and the [manual release checklist](spikes.md#manual-release-checklist). Add new measurements here rather than re-arguing settled platform quirks without new data.
- **Historical release & dependency logs** — Point-in-time validation records kept as engineering evidence:
  - Release validations: [v1.3.0](v1.3.0-validation.md), [v1.4.0](v1.4.0-validation.md), [v2.0.0](v2.0.0-validation.md), [v2.1.0](v2.1.0-validation.md), [v2.2.0](v2.2.0-validation.md), [v3.0.0](v3.0.0-validation.md)
  - v3 dependency audits: [dependency-update-v3.md](dependency-update-v3.md), [hatchzip-update.md](hatchzip-update.md)
