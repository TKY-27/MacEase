# MacEase

- Start with [CONTRIBUTING.md](CONTRIBUTING.md) for setup, checks, style and review. Product decisions follow [docs/SPEC.md](docs/SPEC.md) over code. Check [ADRs](docs/adr/README.md) for rationale and [spikes](docs/spikes.md) for measured macOS constraints.
- Route original-file changes through `FileCommitter` (SPEC §3.5). Finder Sync actions arrive off-main. Read only the tag and selection, then open the host URL (§3.3).
- Before changing dependencies, check SPEC §§3.7, 22–25 and ADR 0013. Never adapt copyleft code.
- Run `make lint` and `make test`. Use `make test-app` for the host and `make test-device` for hardware acceptance. Never weaken tests or capability probes.
