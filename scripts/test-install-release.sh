#!/bin/bash
set -euo pipefail

[[ $# == 2 ]] || { echo "usage: $0 RELEASE_DMG PUBLISHED_SHA256" >&2; exit 1; }
installer="$(cd "$(dirname "$0")" && pwd)/install-release.sh"
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
image="$scratch/MacEase.dmg"
destination="$scratch/Applications"
app="$destination/MacEase.app"
ditto "$1" "$image"
checksum=$2
xattr -w com.apple.quarantine "0083;$(printf %x "$(date +%s)");Safari;$(uuidgen)" "$image"

reject() {
    local message=$1
    shift
    if "$installer" "$@" "$destination" >"$scratch/result" 2>&1; then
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

# A valid signature from another publisher.
foreign="$scratch/foreign.dmg"
cp /bin/ls "$foreign"
xattr -w com.apple.quarantine "$(xattr -p com.apple.quarantine "$image")" "$foreign"
digest=$(shasum -a 256 "$foreign")
reject 'unexpected DMG signing certificate' "$foreign" "${digest%% *}"
[[ ! -e "$app" ]]

"$installer" "$image" "$checksum" "$destination"
codesign --verify --deep --strict "$app"
for part in "$app" "$app/Contents/PlugIns/MacEaseFinderSync.appex" "$app/Contents/Resources/macease-age"; do
    [[ -n "$(xattr -p com.apple.quarantine "$part")" ]]
done
original=$(stat -f '%i' "$app")
reject 'already exists' "$image" "$checksum"
[[ $(stat -f '%i' "$app") == "$original" ]]
[[ -z "$(find "$destination" -name '.MacEase-install.*' -print)" ]]
