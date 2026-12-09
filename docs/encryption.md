# File Protection (`macease-age`)

**Encrypt or Decrypt…** protects single regular files using the standard [age v1 file format](https://age-encryption.org/v1) and its built-in `scrypt` passphrase recipient — never a proprietary container or custom key-derivation scheme. Files encrypted in MacEase open directly in the upstream `age` CLI, and standard `scrypt` `.age` files open directly in MacEase.

## Build & Packaging

The helper lives in `Vendor/AgeBridge` (Go 1.26.5+, `CGO_ENABLED=0`, linking official `filippo.io/age` `v1.3.2`).

```sh
scripts/build-age.sh   # writes and ad-hoc signs Vendor/build/macease-age
make test-age          # runs Go unit tests in Vendor/AgeBridge
```

Packaging bundles the binary at `MacEase.app/Contents/Resources/macease-age`. All module dependencies (`filippo.io/age`, `filippo.io/hpke`, `golang.org/x/crypto`, `golang.org/x/sys`) are pinned in `Vendor/AgeBridge/go.mod` and `go.sum`, with license texts under `Vendor/AgeBridge/licenses/` (BSD-3-Clause and permissive licenses).

## Passphrase & Verification Protocol

`FileProtection` (`Packages/MacEaseKit/Sources/Engine/Operations/Protection/FileProtection.swift`) runs `macease-age` as a separate process:

- **Passphrase transport**: Delivered over `stdin` as a 4-byte big-endian UTF-8 byte length followed by the passphrase bytes (1–4,096 UTF-8 bytes; new encryption passwords require **at least 12 characters / 12 UTF-8 bytes** and confirmation). Passphrases never touch CLI arguments, environment variables, temporary files, logs, or history, and forgotten passphrases cannot be recovered.
- **Verification before commit**:
  - **Encrypt**: Writes a staged `<name>.age` file, then immediately runs `macease-age verify` to decrypt it and confirm an exact byte-count and SHA-256 match against the source before publishing.
  - **Decrypt**: Completes full `age` stream authentication into private staging before publishing `<stem>` (including authenticated empty plaintexts).
  - **Originals stay untouched**: Both directions check the source's identity stamp and commit a collision-safe new file (`Derived` mode).
- **Resource & error hygiene**: The Go bridge caps accepted `scrypt` work factors at `2^20` and emits only a fixed `MACEASE_AGE_ERROR:<category>` token (`authentication`, `disk-full`, `permission`, `integrity`, `io`) on `stderr` — never raw library messages or secret material.
