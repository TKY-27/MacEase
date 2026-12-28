#!/bin/bash
set -euo pipefail
export PATH=/usr/bin:/bin:/usr/sbin:/sbin

die() { echo "error: $*" >&2; exit 1; }

version='@MACEASE_VERSION@'
expected='@MACEASE_SHA256@'
[[ $version =~ ^[0-9]+(\.[0-9]+){1,2}$ && $expected =~ ^[0-9a-f]{64}$ ]] || die "unstamped release installer"
[[ -n ${BASH_SOURCE[0]:-} ]] || die "verify the downloaded installer before running it from disk"
[[ $# -le 2 ]] || die "usage: $0 [APPLICATIONS_DIRECTORY [LOCAL_DMG]]"
destination=${1:-/Applications}
image=${2:-}
if [[ -n "$image" && $image != /* ]]; then image="$PWD/$image"; fi
[[ -d "$destination" && -w "$destination" ]] || die "Applications directory is not writable: $destination"
destination=$(cd "$destination" && pwd -P)
installed="$destination/MacEase.app"
[[ ! -L "$installed" ]] || die "refusing to replace a symbolic link: $installed"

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

cd "$stage"
if [[ -n "$image" ]]; then
    cp -pL "$image" release.dmg
else
    release_url="https://github.com/TKY-27/MacEase/releases/download/v$version/MacEase-$version.dmg"
    curl --disable --fail --silent --show-error --location --proto '=https' --proto-redir '=https' \
        --output release.dmg "$release_url"
fi
actual=$(shasum -a 256 release.dmg)
[[ ${actual%% *} == "$expected" ]] || die "DMG checksum mismatch"
codesign --verify --strict release.dmg || die "invalid DMG signature"
codesign -d --extract-certificates=image-cert release.dmg
certificate=$(shasum -a 256 image-cert0)
pin=3893117e1eb91e96e9779d58748bf8577c940c6b3d83b2d5dd307034ba1a7f8b
[[ ${certificate%% *} == "$pin" ]] || die "unexpected DMG signing certificate"

mkdir "$volume"
hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$volume" release.dmg -quiet
# The pinned signer replaces Gatekeeper review.
if ! ditto --noqtn --noclone --hfsCompression "$volume/MacEase.app" MacEase.app; then
    rm -rf MacEase.app
    ditto --noqtn "$volume/MacEase.app" MacEase.app
fi
hdiutil detach "$volume" -quiet
verify_app() {
    local bundle=$1 identifier
    codesign --verify --deep --strict "$bundle" || die "invalid app signature: $bundle"
    codesign -d --extract-certificates=app-cert "$bundle" || die "unexpected app signing certificate: $bundle"
    cmp -s image-cert0 app-cert0 || die "unexpected app signing certificate: $bundle"
    rm app-cert0
    identifier=$(plutil -extract CFBundleIdentifier raw "$bundle/Contents/Info.plist")
    [[ $identifier == io.github.tky27.MacEase ]] || die "unexpected app identifier: $bundle"
}
verify_app MacEase.app
app_version=$(plutil -extract CFBundleShortVersionString raw MacEase.app/Contents/Info.plist)
[[ $app_version == "$version" ]] || die "unexpected app version: $app_version"

if [[ -e "$installed" || -L "$installed" ]]; then
    [[ -d "$installed" && ! -L "$installed" ]] || die "refusing to replace $installed"
    verify_app "$installed"
    installed_version=$(plutil -extract CFBundleShortVersionString raw "$installed/Contents/Info.plist")
    newest=$(printf "%s\n%s\n" "$version" "$installed_version" | sort -V | tail -1)
    [[ $newest == "$version" ]] || die "installed MacEase $installed_version is newer than $version"
    # Commit the complete bundle with its metadata.
    osascript -l JavaScript - "$installed" "$stage/MacEase.app" <<'JXA'
ObjC.import('Foundation')
function run(paths) {
    const installed = $.NSURL.fileURLWithPath(paths[0])
    const staged = $.NSURL.fileURLWithPath(paths[1])
    // Reading a Ref() error crashes osascript.
    const failure = $()
    const replaced = $.NSFileManager.defaultManager.replaceItemAtURLWithItemAtURLBackupItemNameOptionsResultingItemURLError(
        installed, staged, $(), $.NSFileManagerItemReplacementUsingNewMetadataOnly, $(), failure)
    if (!replaced) throw Error(ObjC.unwrap(failure.localizedDescription))
}
JXA
else
    mv -n MacEase.app "$destination/"
    [[ ! -e MacEase.app ]] || die "$installed already exists"
fi
echo "Installed $installed"
if [[ $# -eq 0 ]]; then open "$installed"; fi
