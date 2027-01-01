#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
lock="$root/Vendor/deps.lock"
licenses="$root/Vendor/build/licenses"
output="${1:-$root/Vendor/build/THIRD_PARTY_NOTICES.txt}"
resolved="$root/Packages/MacEaseKit/Package.resolved"
package_licenses="$root/Vendor/licenses"
media_notices="$root/Vendor/build/media-tools/THIRD_PARTY_NOTICES.txt"

# Carrier pins prevent stale bundled notices.
swift_packages=(
    "swift-cmark 0.9.0 BSD-2-Clause swift-cmark 0.9.0 https://github.com/swiftlang/swift-cmark"
    "yams 6.2.2 MIT yams 6.2.2 https://github.com/jpsim/Yams"
    "libyaml acd6f6f014c25e46363e718381e0b35205df2d83 MIT yams 6.2.2 https://github.com/yaml/libyaml"
)

toml_header="$root/Packages/MacEaseKit/Sources/TOMLBridge/toml.hpp"
toml_pin="$(awk '$1 == "tomlplusplus" { print }' "$lock")"
read -r toml_name toml_version toml_license toml_hash toml_url _ <<<"$toml_pin"
[[ "$toml_name" == "tomlplusplus" && -f "$toml_header" ]] || {
    echo "error: vendored toml++ source or pin is missing" >&2
    exit 1
}
[[ "$(shasum -a 256 "$toml_header" | cut -d' ' -f1)" == "$toml_hash" ]] || {
    echo "error: vendored toml++ SHA-256 mismatch" >&2
    exit 1
}

foundation_pin="$(awk '$1 == "swift-corelibs-foundation" { print }' "$lock")"
read -r foundation_name foundation_version foundation_license foundation_hash foundation_url _ <<<"$foundation_pin"
foundation_notice="$package_licenses/swift-corelibs-foundation/LICENSE"
[[ "$foundation_name" == "swift-corelibs-foundation" && -f "$foundation_notice" ]] || {
    echo "error: swift-corelibs-foundation license or pin is missing" >&2
    exit 1
}
[[ "$(shasum -a 256 "$foundation_notice" | cut -d' ' -f1)" == "$foundation_hash" ]] || {
    echo "error: swift-corelibs-foundation license SHA-256 mismatch" >&2
    exit 1
}

[[ ! -d "$root/Vendor/build/media-tools" || -f "$media_notices" ]] || {
    echo "error: run scripts/build-media-tools.sh first" >&2
    exit 1
}

[[ -d "$licenses" ]] || { echo "error: run scripts/build-deps.sh first" >&2; exit 1; }
[[ -s "$licenses/swiftoffice/LICENSE" && -s "$licenses/swiftoffice/THIRD_PARTY_NOTICES.md" ]] || {
    echo "error: missing SwiftOffice license or Unicode notices" >&2
    exit 1
}

python3 - "$lock" "$resolved" "${swift_packages[@]}" <<'PY'
import json
from pathlib import Path
import re
import sys

approved = {
    "0BSD", "Apache-2.0", "Apache-2.0-with-Swift-exception", "BSD-2-Clause",
    "BSD-3-Clause", "MIT", "MIT-or-Apache-2.0", "Unicode-3.0",
}
media_licenses = {
    "gallery-dl": "GPL-2.0-only", "certifi": "MPL-2.0", "cpython": "PSF-2.0",
    "ffmpeg": "LGPL-2.1-or-later", "lame": "LGPL-2.0-or-later", "yt-dlp": "Unlicense",
    "ejs": "Unlicense+MIT+ISC", "ejs-wheel": "Unlicense+MIT+ISC",
}
native = Path(sys.argv[1])
for manifest, exceptions, bundled in (
    (native, {"swiftoffice": "MIT+Unicode-3.0"}, "tomlplusplus"),
    (native.with_name("media-tools.lock"), media_licenses, "ejs-wheel"),
):
    seen = {}
    for line in manifest.read_text().splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        name, version, license_id, digest, url, files = line.split()
        if name in seen or not re.fullmatch("[0-9a-f]{64}", digest) or not url.startswith("https://"):
            sys.exit(f"error: invalid or duplicate pin in {manifest.name}: {name}")
        allowed = license_id == exceptions[name] if name in exceptions else license_id in approved
        if not allowed or (files == "-" and name != bundled):
            sys.exit(f"error: review license and notices for {name} ({license_id})")
        seen[name] = version
    if "ejs-wheel" in seen and seen.get("ejs") != seen["ejs-wheel"]:
        sys.exit("error: EJS wheel requires matching source notices")

pins = json.loads(Path(sys.argv[2]).read_text())["pins"]
resolved = {pin["identity"]: pin["state"]["version"] for pin in pins}
expected = {}
for entry in sys.argv[3:]:
    name, version, license_id, carrier, required, url = entry.split()
    if resolved.get(carrier) != required:
        sys.exit(f"error: notices for {name} require {carrier} {required}")
    expected[carrier] = required
if len(resolved) != len(pins) or resolved != expected:
    sys.exit("error: duplicate Swift pins or missing third-party notices")
PY

notice() {
    local name="$1" version="$2" license="$3" url="$4" directory="$5" file
    echo "================================================================================"
    echo "$name $version ($license)"
    echo "$url"
    echo "================================================================================"
    for file in "$directory"/*; do
        echo
        echo "--- $(basename "$file") ---"
        echo
        cat "$file"
    done
    echo
}

staging="$(mktemp "$output.XXXXXX")"
trap 'rm -f "$staging"' EXIT
{
    echo "MacEase includes the following third-party software."
    if [[ -f "$media_notices" ]]; then cat "$media_notices"; fi
    if [[ -f "$root/Vendor/build/ai-audio/THIRD_PARTY_NOTICES.txt" ]]; then
        cat "$root/Vendor/build/ai-audio/THIRD_PARTY_NOTICES.txt"
    fi
    if [[ -f "$root/Vendor/build/macease-age" ]]; then
        notice "age" "1.3.2" "BSD-3-Clause" "https://github.com/FiloSottile/age" "$root/Vendor/AgeBridge/licenses"
    fi
    if [[ -d "$root/Vendor/build/upscaler" ]]; then
        echo "Swin2SR classical SR x2 (Apache-2.0)"
        echo "https://huggingface.co/caidas/swin2SR-classical-sr-x2-64"
        cat "$root/Vendor/build/upscaler/MODEL_CARD.md" "$root/Vendor/build/upscaler/LICENSE-2.0.txt"
    fi
    cat "$root/Vendor/build/hatchzip-third-party.txt"
    echo
    while read -r name version license _ url files; do
        [[ -z "$name" || "$name" == \#* || "$name" == "swift-corelibs-foundation" \
            || "$files" == "-" ]] && continue
        notice "$name" "$version" "$license" "$url" "$licenses/$name"
    done <"$lock"
    echo "================================================================================"
    echo "MacEase JSON comparison attribution"
    echo "================================================================================"
    cat "$root/Vendor/JSONCompare/NOTICE"
    echo
    notice "$foundation_name" "$foundation_version" "$foundation_license" \
        "$foundation_url" "$package_licenses/swift-corelibs-foundation"
    notice "$toml_name" "$toml_version" "$toml_license" "$toml_url" "$package_licenses/$toml_name"
    for entry in "${swift_packages[@]}"; do
        read -r name version license _ _ url <<<"$entry"
        notice "$name" "$version" "$license" "$url" "$package_licenses/$name"
    done
} >"$staging"
chmod 644 "$staging"
mv -f "$staging" "$output"

echo "Wrote $output"
