#!/usr/bin/env bash
# Installs the Debug build under a stable local signature, so privacy grants
# survive rebuilds; ad hoc signatures change with every build.
set -euo pipefail

[[ $# -le 1 ]] || { echo "usage: $0 [APPLICATIONS_DIRECTORY]" >&2; exit 1; }
root="$(cd "$(dirname "$0")/.." && pwd)"
signing="$HOME/Library/Application Support/MacEase Dev Signing"
identity="MacEase Dev Local"
keychain="$signing/dev.keychain-db"
built="$root/build/DerivedData/Build/Products/Debug/MacEase Dev.app"
destination="${1:-/Applications}"
installed="$destination/MacEase Dev.app"
work=""
stage=""
cleanup() { rm -rf "$work" "$stage"; }
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

if [[ ! -f "$keychain" ]]; then
    umask 077
    mkdir -p "$signing"
    work="$(mktemp -d)"
    cat >"$work/openssl.cnf" <<EOF
[req]
distinguished_name = subject
prompt = no
[subject]
CN = $identity
[codesign]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF
    openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
        -config "$work/openssl.cnf" -extensions codesign \
        -keyout "$work/key.pem" -out "$work/certificate.pem" 2>/dev/null
    openssl rand -hex 32 >"$signing/password.txt"
    password="$(cat "$signing/password.txt")"
    # Older `security import` versions reject PBES2 archives.
    openssl pkcs12 -export -name "$identity" -inkey "$work/key.pem" -in "$work/certificate.pem" \
        -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 \
        -passout "pass:$password" -out "$work/identity.p12"
    security create-keychain -p "$password" "$keychain"
    security set-keychain-settings "$keychain"
    security unlock-keychain -p "$password" "$keychain"
    security import "$work/identity.p12" -k "$keychain" -P "$password" -T /usr/bin/codesign >/dev/null
    security set-key-partition-list -S apple-tool:,apple: -s -k "$password" "$keychain" >/dev/null
fi
security unlock-keychain -p "$(cat "$signing/password.txt")" "$keychain"

sign_args=(--force --timestamp=none --sign "$identity" --keychain "$keychain")
# A killed run leaves its staging behind.
rm -rf "$destination"/.MacEase-Dev-install.*
# Same volume makes the swap a rename.
stage="$(mktemp -d "$destination/.MacEase-Dev-install.XXXXXXXX")"
staged="$stage/MacEase Dev.app"
ditto "$built" "$staged"
"$root/scripts/sign-bundled-code.sh" "$staged/Contents/Resources" "${sign_args[@]}" >/dev/null
# Preserve Xcode's expanded entitlements.
for extension in "$staged/Contents/PlugIns"/*.appex; do
    codesign "${sign_args[@]}" --options runtime --preserve-metadata=entitlements "$extension"
done
codesign "${sign_args[@]}" --options runtime --preserve-metadata=entitlements "$staged"
# Signing rewrites compressed executables.
mv "$staged" "$stage/signed.app"
if ! ditto --noclone --hfsCompression "$stage/signed.app" "$staged"; then
    rm -rf "$staged"
    ditto "$stage/signed.app" "$staged"
fi
python3 "$root/scripts/verify-signing.py" "$staged" --configuration Debug >/dev/null
codesign --verify --deep --strict "$staged"

if [[ -e "$installed" || -L "$installed" ]]; then
    # A failed replacement keeps the original.
    osascript -l JavaScript - "$installed" "$staged" <<'JXA'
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
    mv -n "$staged" "$destination/"
    [[ ! -e "$staged" ]] || { echo "error: $installed already exists" >&2; exit 1; }
fi
pkill -x "MacEase Dev" || true
# Finder must load the installed copy.
for extension in "$built/Contents/PlugIns"/*.appex; do
    # The build copy may not be registered.
    pluginkit -r "$extension" 2>/dev/null || true
done
for extension in "$installed/Contents/PlugIns"/*.appex; do pluginkit -a "$extension"; done
open "$installed"
echo "Installed and opened $installed"
