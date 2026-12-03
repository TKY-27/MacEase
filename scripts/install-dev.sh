#!/usr/bin/env bash
# Installs the Debug build under a stable local signature, so privacy grants
# survive rebuilds; ad hoc signatures change with every build.
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
signing="$HOME/Library/Application Support/MacEase Dev Signing"
identity="MacEase Dev Local"
keychain="$signing/dev.keychain-db"
built="$root/build/DerivedData/Build/Products/Debug/MacEase Dev.app"
installed="/Applications/MacEase Dev.app"

if [[ ! -f "$keychain" ]]; then
    umask 077
    mkdir -p "$signing"
    work="$(mktemp -d)"
    trap 'rm -rf "$work"' EXIT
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
pkill -x "MacEase Dev" || true
rm -rf "$installed"
ditto "$built" "$installed"
"$root/scripts/sign-bundled-code.sh" "$installed/Contents/Resources" "${sign_args[@]}" >/dev/null
# Preserve Xcode's expanded entitlements.
for extension in "$installed/Contents/PlugIns"/*.appex; do
    codesign "${sign_args[@]}" --options runtime --preserve-metadata=entitlements "$extension"
done
codesign "${sign_args[@]}" --options runtime --preserve-metadata=entitlements "$installed"
python3 "$root/scripts/verify-signing.py" "$installed" --configuration Debug >/dev/null
codesign --verify --deep --strict "$installed"
# Finder must load the installed copy.
for extension in "$built/Contents/PlugIns"/*.appex; do
    # The build copy may not be registered.
    pluginkit -r "$extension" 2>/dev/null || true
done
for extension in "$installed/Contents/PlugIns"/*.appex; do pluginkit -a "$extension"; done
open "$installed"
echo "Installed and opened $installed"
