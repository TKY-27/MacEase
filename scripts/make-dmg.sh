#!/usr/bin/env bash
# MACEASE_ALLOW_ADHOC=1 is only for local testing.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
identity="MacEase Release"
app_name="MacEase"
archive="$root/build/$app_name.xcarchive"
staging="$root/build/dmg"
dist="$root/dist"

sign_args=(--force --timestamp=none)
if [[ -n "${MACEASE_SIGNING_KEYCHAIN:-}" ]]; then
    if ! security find-certificate -c "$identity" "$MACEASE_SIGNING_KEYCHAIN" >/dev/null; then
        echo "error: no \"$identity\" certificate in $MACEASE_SIGNING_KEYCHAIN" >&2
        exit 1
    fi
    verify_args=(--pinned)
    sign_args+=(--sign "$identity" --keychain "$MACEASE_SIGNING_KEYCHAIN")
elif [[ "${MACEASE_ALLOW_ADHOC:-}" == 1 ]]; then
    echo "warning: signing ad hoc; this DMG is for local testing only" >&2
    verify_args=(--adhoc)
    sign_args+=(--sign -)
else
    echo "error: no signing identity configured." >&2
    echo "Set MACEASE_SIGNING_KEYCHAIN to an unlocked keychain file holding \"$identity\"" >&2
    echo "(see scripts/create-signing-identity.sh), or MACEASE_ALLOW_ADHOC=1 for a local test build." >&2
    exit 1
fi

cd "$root"
scripts/build-media-tools.sh
scripts/build-hatchzip.sh
scripts/build-swiftoffice.sh
scripts/build-age.sh
scripts/build-ai-audio.sh
scripts/build-upscaler.sh
scripts/generate-notices.sh
xcodegen generate
rm -rf "$archive"
xcodebuild -project "$app_name.xcodeproj" -scheme "$app_name" -destination 'generic/platform=macOS' ARCHS=arm64 \
    -derivedDataPath build/DerivedData -archivePath "$archive" -quiet archive

app="$archive/Products/Applications/$app_name.app"
appex="$app/Contents/PlugIns/MacEaseFinderSync.appex"

"$root/scripts/sign-bundled-code.sh" "$app/Contents/Resources" "${sign_args[@]}"

# Preserve Xcode's expanded entitlements.
codesign "${sign_args[@]}" --options runtime --preserve-metadata=entitlements "$appex"
codesign "${sign_args[@]}" --options runtime --preserve-metadata=entitlements "$app"

python3 "$root/scripts/verify-signing.py" "$app" --configuration Release "${verify_args[@]}"
codesign --verify --deep --strict --verbose=2 "$app"
spctl --assess --type execute --verbose=4 "$app" \
    || echo "note: Gatekeeper rejects unnotarized builds until Open Anyway" >&2

version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
dmg_name="$app_name-$version.dmg"
rm -rf "$staging"
mkdir -p "$staging" "$dist"
ditto "$app" "$staging/$app_name.app"
ln -s /Applications "$staging/Applications"
mkdir "$staging/.background"
cp "$root/scripts/dmg-background.tiff" "$staging/.background/background.tiff"
# No Finder scripting: it needs Automation consent.
writable="$root/build/$app_name-writable.dmg"
hdiutil create -volname "$app_name" -srcfolder "$staging" -fs HFS+ -format UDRW -ov "$writable"
volume="$(hdiutil attach -nobrowse -noautoopen "$writable" | awk -F '\t' 'END { print $NF }')"
trap 'hdiutil detach "$volume" -quiet' EXIT
swift "$root/scripts/make-dmg-window.swift" layout "$volume"
sync
# Indexing can hold a fresh volume briefly.
detached=false
for _ in 1 2 3 4 5 6; do
    if hdiutil detach "$volume" -quiet; then
        detached=true
        break
    fi
    sleep 5
done
if [[ "$detached" != true ]]; then
    hdiutil detach "$volume" -force
fi
trap - EXIT
# LZMA: about 26% smaller than UDZO.
hdiutil convert "$writable" -format ULMO -ov -o "$dist/$dmg_name"
rm "$writable"
codesign "${sign_args[@]}" "$dist/$dmg_name"
codesign --verify --strict --verbose=2 "$dist/$dmg_name"
(cd "$dist" && shasum -a 256 "$dmg_name" >"$dmg_name.sha256")
read -r dmg_digest _ < "$dist/$dmg_name.sha256"
scripts/stamp-installer.sh "$version" "$dmg_digest" > "$staging/install.sh"
codesign "${sign_args[@]}" --identifier io.github.tky27.MacEase.install --detached "$staging/install.sh.sig" "$staging/install.sh"
codesign --verify --strict --detached "$staging/install.sh.sig" "$staging/install.sh"
mv "$staging/install.sh" "$staging/install.sh.sig" "$dist/"

source_name="$app_name-$version-media-tools-sources.tar.xz"
source_archive="$root/Vendor/build/media-tools-sources.tar.xz"
source_staging="$(mktemp -d "$dist/.media-sources.XXXXXX")"
trap 'rm -rf "$source_staging"' EXIT
cp "$source_archive" "$source_staging/$source_name"
copied_checksum="$(cd "$source_staging" && shasum -a 256 "$source_name")"
if ! printf '%s\n' "${copied_checksum%% *}" | cmp -s "$source_archive.sha256" -; then
    echo "error: media source archive or checksum changed; rebuild media tools with --force" >&2
    exit 1
fi
printf '%s\n' "$copied_checksum" > "$source_staging/$source_name.sha256"
mv "$source_staging/$source_name" "$source_staging/$source_name.sha256" "$dist/"
echo "Wrote $dist/$dmg_name"
