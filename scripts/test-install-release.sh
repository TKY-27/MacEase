#!/bin/bash
set -euo pipefail

[[ $# == 3 ]] || { echo "usage: $0 RELEASE_VERSION RELEASE_DMG PUBLISHED_SHA256" >&2; exit 1; }
scripts=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
version=$1
checksum=$3
image="$scratch/MacEase.dmg"
destination="$scratch/Applications"
app="$destination/MacEase.app"
installer="$scratch/install.sh"
mkdir "$destination"
ditto "$2" "$image"
stamp() {
    "$scripts/stamp-installer.sh" "$version" "$1" > "$installer"
}
if bash "$scripts/install-release.sh" "$destination" >"$scratch/result" 2>&1; then exit 1; fi
grep -F 'unstamped release installer' "$scratch/result"
stamp "$checksum"
if bash -s -- "$destination" < "$installer" >"$scratch/result" 2>&1; then exit 1; fi
grep -F 'verify the downloaded installer' "$scratch/result"
xattr -w com.apple.quarantine "0083;$(printf %x "$(date +%s)");Safari;$(uuidgen)" "$image"

reject() {
    local message=$1
    stamp "$3"
    if bash "$installer" "$destination" "$2" >"$scratch/result" 2>&1; then
        echo "unexpected success: $message" >&2
        exit 1
    fi
    grep -F "$message" "$scratch/result"
}

touch "$scratch/local.dmg"
reject 'use a browser-downloaded DMG' "$scratch/local.dmg" "$checksum"
[[ ! -e "$app" ]]

reject 'DMG checksum mismatch' "$image" "$(printf '%064d' 0)"
[[ ! -e "$app" ]]

damaged="$scratch/damaged.dmg"
ditto "$image" "$damaged"
python3 - "$damaged" <<'PYTHON'
import sys

with open(sys.argv[1], "r+b") as image:
    original = image.read(1)
    image.seek(0)
    image.write(bytes([original[0] ^ 1]))
PYTHON
digest=$(shasum -a 256 "$damaged")
reject 'invalid DMG signature' "$damaged" "${digest%% *}"
[[ ! -e "$app" ]]

# A valid signature from another publisher.
foreign="$scratch/foreign.dmg"
cp /bin/ls "$foreign"
xattr -w com.apple.quarantine "$(xattr -p com.apple.quarantine "$image")" "$foreign"
digest=$(shasum -a 256 "$foreign")
reject 'unexpected DMG signing certificate' "$foreign" "${digest%% *}"
[[ ! -e "$app" ]]

osacompile -o "$app" -e 'return 1'
codesign --force --sign - --identifier org.example.ForeignApp "$app"
original=$(stat -f '%i' "$app")
reject 'unexpected app signing certificate' "$image" "$checksum"
[[ $(stat -f '%i' "$app") == "$original" ]]
codesign --verify --strict -R='identifier "org.example.ForeignApp"' "$app"
mv "$app" "$scratch/Foreign.app"

bash "$installer" "$destination" "$image"
codesign --verify --deep --strict "$app"
for part in "$app" "$app/Contents/PlugIns/MacEaseFinderSync.appex" "$app/Contents/Resources/macease-age"; do
    [[ -n "$(xattr -p com.apple.quarantine "$part")" ]]
done
original=$(stat -f '%i' "$app")
bash "$installer" "$destination" "$image"
[[ $(stat -f '%i' "$app") != "$original" ]]
codesign --verify --deep --strict "$app"
[[ -n "$(xattr -p com.apple.quarantine "$app")" ]]
[[ -z "$(find "$destination" -name '.MacEase-install.*' -print)" ]]
