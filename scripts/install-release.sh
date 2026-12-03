#!/bin/bash
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

die() { echo "error: $*" >&2; exit 1; }

[[ $# -ge 2 && $# -le 3 ]] || die "usage: $0 DOWNLOADED_DMG PUBLISHED_SHA256 [APPLICATIONS_DIRECTORY]"
[[ $2 =~ ^[0-9a-f]{64}$ ]] || die "expected the published 64-character SHA-256"
image=$1
[[ $image == /* ]] || image="$PWD/$image"
expected=$2
destination=${3:-"$HOME/Applications"}
[[ -f "$image" ]] || die "DMG not found: $image"
mkdir -p "$destination"
destination=$(cd "$destination" && pwd -P)
installed="$destination/MacEase.app"
[[ ! -e "$installed" && ! -L "$installed" ]] || die "$installed already exists"

stage=$(mktemp -d "$destination/.MacEase-install.XXXXXXXX")
volume="$stage/volume"
cleanup() {
    if [[ -d "$volume" ]] && ! rmdir "$volume" 2>/dev/null; then
        hdiutil detach "$volume" -quiet || { echo "Could not eject $volume; kept $stage" >&2; exit 1; }
    fi
    rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

# Verify and mount the same private copy.
cp -pL "$image" "$stage/release.dmg"
cd "$stage"
[[ -n "$(xattr -p com.apple.quarantine release.dmg)" ]] || die "use a browser-downloaded DMG"
actual=$(shasum -a 256 release.dmg)
[[ ${actual%% *} == "$expected" ]] || die "DMG checksum mismatch"
codesign --verify --strict release.dmg
codesign -d --extract-certificates=image-cert release.dmg
certificate=$(shasum -a 256 image-cert0)
pin=3893117e1eb91e96e9779d58748bf8577c940c6b3d83b2d5dd307034ba1a7f8b
[[ ${certificate%% *} == "$pin" ]] || die "unexpected DMG signing certificate"

mkdir "$volume"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$volume" release.dmg -quiet
ditto --qtn "$volume/MacEase.app" MacEase.app
hdiutil detach "$volume" -quiet
codesign --verify --deep --strict MacEase.app
codesign -d --extract-certificates=app-cert MacEase.app
cmp -s image-cert0 app-cert0 || die "unexpected app signing certificate"
identifier=$(plutil -extract CFBundleIdentifier raw MacEase.app/Contents/Info.plist)
[[ $identifier == io.github.tky27.MacEase ]] || die "unexpected app identifier"
[[ -n "$(xattr -p com.apple.quarantine MacEase.app)" ]] || die "app lost download quarantine"

mv -n MacEase.app "$destination/"
[[ ! -e MacEase.app ]] || die "$installed already exists"
echo "Installed $installed. Open it in Finder to complete the macOS security check."
