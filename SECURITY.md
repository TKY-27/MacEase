# Security Policy

## Supported Versions

Security fixes ship on the **latest stable release** (currently `5.x`) and `main`. Older major and minor releases do not receive backported patches.

| Version | Supported |
| --- | --- |
| Latest stable release (`5.x`) & `main` | Yes |
| `< 5.0` | No |

## Reporting a Vulnerability

Please report security issues privately through **[GitHub Security Advisories](https://github.com/TKY-27/MacEase/security/advisories/new)** rather than opening a public issue.

Helpful details to include:

- MacEase version and macOS version
- Clear description of what an attacker or crafted input can achieve
- Minimal reproduction steps or sample file (please scrub personal data from files and logs first)

## What's in Scope

MacEase processes untrusted local files and explicitly requested public media URLs using Apple frameworks, permissively licensed native libraries, and isolated helper executables. Reports in scope include:

- Crafted files or archives that crash MacEase, traverse paths, or modify/delete files outside the user's intended destination
- Escapes or privilege bypasses across the Finder Sync extension sandbox or the `macease://` URL token check
- Bypasses of Finder Preview's quarantine/offline HTML guards, redaction pixel/metadata stripping, or download public-network restrictions
- Known vulnerabilities in a bundled dependency version that MacEase currently ships

## Release Signing & Runtime Boundaries

Release builds are signed with the project's persistent self-signed certificate (**MacEase Release**) so macOS privacy grants survive updates; they are **not** Apple Developer ID signed or notarized. Before opening a release:

- **DMG downloads**: Verify `MacEase-<version>.dmg` against the `.dmg.sha256` checksum on its GitHub Release, then use **Open Anyway** on first launch.
- **Terminal installer**: Verify `install.sh` against `install.sh.sig` and the pinned certificate hash using the `codesign --verify` snippet in [README.md](README.md#install) before executing it.

Every Mach-O binary in Debug and Release builds enables **Hardened Runtime** (verified automatically during build and packaging by `scripts/verify-signing.py`):

| Component | Sandbox | Library Validation | Extra Entitlements / Boundaries |
| --- | --- | --- | --- |
| **Host app** (`MacEase.app`) | Unsandboxed (processes user selections in place) | Enabled | `com.apple.security.automation.apple-events` (Finder selection reads only) |
| **Finder extension** (`MacEaseFinderSync.appex`) | App Sandbox enabled | Enabled | Read-only home-relative exception for `menu.json`; performs zero file I/O on selections |
| **`macease-age` & `macease-hatchzip`** | Unsandboxed helper processes | Enabled | No extra entitlements; passphrases/requests travel over pipes, never CLI args |
| **`swiftoffice`** | Unsandboxed helper process | Enabled | Offline PPTX rendering to PDF. No extra entitlements. |
| **Bundled Python, `ffmpeg`, `ffprobe`, and `sherpa-onnx` CLIs** | Unsandboxed helper processes | Disabled (`disable-library-validation`) | Required solely to load bundled dylibs signed without an Apple Team ID; **no JIT** or DYLD entitlements |
| **QuickJS-NG solver (`qjs`)** | Unsandboxed helper process | Enabled | Built without `quickjs-libc`, I/O modules, imports, process/file/network APIs, or JIT; exposes only `console.log` (API capability boundary, not an OS sandbox) |
| **`DebugTests` host** *(never shipped)* | Unsandboxed test host | Disabled | Allows loading unteamed XCTest bundles during `make test-app` |

For deeper background, see [ADR 0069](docs/adr/0069-hardened-runtime.md), [docs/media-tools.md](docs/media-tools.md), and the [Hardened Runtime measurements](docs/spikes.md#hardened-runtime-2026-11-24).
