#!/bin/bash
# Fault injection in a disposable home.
# shellcheck disable=SC2016
set -euo pipefail

scripts=$(cd "$(dirname "$0")" && pwd)
scratch=$(mktemp -d)
trap 'chflags -R nouchg "$scratch"; rm -rf "$scratch"' EXIT
export HOME="$scratch/home"
root="$scratch/root"
stubs="$scratch/stubs"
calls="$scratch/calls"
destination="$scratch/Applications"
app="$destination/MacEase Dev.app"
built="$root/build/DerivedData/Build/Products/Debug/MacEase Dev.app"
pristine="$scratch/pristine.app"

mkdir -p "$HOME/Library/Application Support/MacEase Dev Signing" "$root/scripts" "$stubs" "$destination"
touch "$HOME/Library/Application Support/MacEase Dev Signing/"{dev.keychain-db,password.txt}
cp "$scripts/install-dev.sh" "$root/scripts/"
for bundle in "$built" "$pristine"; do
    mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources" \
        "$bundle/Contents/PlugIns/MacEaseFinderSync.appex" "$bundle/Contents/PlugIns/MacEaseQuickLook.appex"
done
echo new >"$built/Contents/MacOS/MacEase Dev"
echo old >"$pristine/Contents/MacOS/MacEase Dev"
printf '#!/bin/sh\nexit 0\n' >"$built/Contents/Resources/swiftoffice"
chmod +x "$built/Contents/Resources/swiftoffice"

# Stubs log calls; FAULT fails one.
stub() {
    printf '#!/bin/bash\necho "%s $*" >>"%s"\n%s\n' "$1" "$calls" "$2" >"$3"
    chmod +x "$3"
}
stub sign-bundled-code '[[ $FAULT != resources ]]' "$root/scripts/sign-bundled-code.sh"
stub verify-signing '[[ $FAULT != entitlements ]]' "$root/scripts/verify-signing.py"
printf '#!/bin/bash\nexec "$@"\n' >"$stubs/python3"
chmod +x "$stubs/python3"
stub codesign '[[ $FAULT != extension || $* != *.appex ]] && [[ $FAULT != deep || $1 != --verify ]]' "$stubs/codesign"
stub ditto '[[ $FAULT != copy ]] || { mkdir -p "$2/Contents"; exit 23; }
[[ $FAULT != interrupt ]] || { mkdir -p "$2/Contents"; kill -INT "$PPID"; exit 0; }
exec /usr/bin/ditto "$@"' "$stubs/ditto"
for command in security pkill pluginkit open; do stub "$command" '' "$stubs/$command"; done
export PATH="$stubs:$PATH"

install() {
    : >"$calls"
    FAULT=$1 bash "$root/scripts/install-dev.sh" "$destination" >"$scratch/result" 2>&1
}
expect_failure() {
    if install "$1"; then
        echo "unexpected success: $1" >&2
        exit 1
    fi
    [[ -z "$(find "$destination" -mindepth 1 -maxdepth 1 ! -name 'MacEase Dev.app')" ]] \
        || { echo "staging left behind: $1" >&2; exit 1; }
    ! grep -q '^pkill' "$calls" || { echo "stopped the app: $1" >&2; exit 1; }
}
expect_success() {
    install ''
    diff -r "$built" "$app"
    [[ -x "$app/Contents/Resources/swiftoffice" ]]
    [[ -z "$(find "$destination" -mindepth 1 -maxdepth 1 ! -name 'MacEase Dev.app')" ]]
    # Stop comes after every check.
    verified=$(grep -n -m1 '^codesign --verify' "$calls" | cut -d: -f1)
    stopped=$(grep -n -m1 '^pkill' "$calls" | cut -d: -f1)
    (( stopped > verified ))
    grep -q "^pluginkit -a $app/Contents/PlugIns/MacEaseFinderSync.appex" "$calls"
    grep -q "^pluginkit -a $app/Contents/PlugIns/MacEaseQuickLook.appex" "$calls"
}

for fault in copy interrupt resources extension entitlements deep; do
    expect_failure "$fault"
    [[ ! -e "$app" ]] || { echo "partial fresh install: $fault" >&2; exit 1; }
done
expect_success

rm -rf "$app"
ditto "$pristine" "$app"
original=$(stat -f '%i' "$app")
for fault in copy interrupt resources extension entitlements deep swap; do
    # Immutable bundles refuse the replacement.
    if [[ $fault == swap ]]; then chflags uchg "$app"; fi
    expect_failure "$fault"
    if [[ $fault == swap ]]; then
        chflags nouchg "$app"
        grep -q 'execution error: Error' "$scratch/result"
    fi
    diff -r "$pristine" "$app" || { echo "changed the installed app: $fault" >&2; exit 1; }
    [[ $(stat -f '%i' "$app") == "$original" ]]
done
expect_success
echo "install-dev fault injection passed"
