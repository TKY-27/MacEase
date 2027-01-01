#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
read -r _ revision _ checksum url _ < <(awk '$1 == "swiftoffice" { print }' "$root/Vendor/deps.lock")
archive="$root/Vendor/src/swiftoffice-$revision.tar.gz"
out="$root/Vendor/build"
mkdir -p "$root/Vendor/src" "$out/licenses/swiftoffice"
work="$(mktemp -d "$out/.swiftoffice.XXXXXX")"
trap 'rm -rf "$work"' EXIT

if [[ ! -f "$archive" ]] || [[ "$(shasum -a 256 "$archive" | cut -d' ' -f1)" != "$checksum" ]]; then
    curl -fsSL --retry 3 -o "$work/source.tar.gz" "$url"
    if [[ "$(shasum -a 256 "$work/source.tar.gz" | cut -d' ' -f1)" != "$checksum" ]]; then
        echo "error: SwiftOffice source checksum mismatch" >&2
        exit 1
    fi
    mv "$work/source.tar.gz" "$archive"
fi

mkdir "$work/source"
tar -xf "$archive" -C "$work/source" --strip-components 1
build=(swift build --package-path "$work/source" -c release --triple arm64-apple-macosx26.0)
"${build[@]}" --product swiftoffice
binary="$("${build[@]}" --show-bin-path)/swiftoffice"
"$root/scripts/sign-bundled-code.sh" "$binary" --sign -
cp "$work/source/LICENSE" "$work/source/THIRD_PARTY_NOTICES.md" "$out/licenses/swiftoffice/"
mv "$binary" "$out/swiftoffice"
