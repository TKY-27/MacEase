#!/usr/bin/env bash
set -euo pipefail

major="${1:?usage: ci-select-xcode.sh <major-version> [expected-build]}"
expected_build="${2:-}"
apps_dir="${MACEASE_XCODE_APPS_DIR:-/Applications}"

candidates=()
shopt -s nullglob
for entry in "$apps_dir"/Xcode_"${major}"*.app; do
    [[ -d "$entry" ]] || continue
    resolved="$(cd -P "$entry" && pwd -P)"
    # Check both symlink name and resolved bundle path to exclude RC/beta aliases.
    names="$(basename "$entry")"$'\n'"$(basename "$resolved")"
    if grep -qiE '(^|[^[:alnum:]])(beta|rc|release_candidate)([^[:alnum:]]|$)|release_candidate|beta' <<<"$names"; then
        continue
    fi
    candidates+=("$resolved")
done
shopt -u nullglob

if (( ${#candidates[@]} == 0 )); then
    echo "error: stable Xcode $major not found in $apps_dir" >&2
    exit 1
fi

xcode_app="$(printf '%s\n' "${candidates[@]}" | sort -u | sort -V | tail -n 1)"
[[ -d "$xcode_app" ]] || { echo "error: stable Xcode $major not found: $xcode_app" >&2; exit 1; }

if [[ "${MACEASE_XCODE_DRY_RUN:-0}" == 1 ]]; then
    printf '%s\n' "$xcode_app"
    exit 0
fi

sudo xcode-select --switch "$xcode_app"
version_output="$(xcodebuild -version)"
printf '%s\n' "$version_output"
xcode_build="$(awk '/^Build version / { print $3 }' <<<"$version_output")"
[[ -n "$xcode_build" ]] || { echo "error: could not parse Xcode build version" >&2; exit 1; }
if [[ -n "$expected_build" && "$xcode_build" != "$expected_build" ]]; then
    echo "error: Xcode build mismatch: expected $expected_build, got $xcode_build ($xcode_app)" >&2
    exit 1
fi
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
    printf 'xcode-build=%s\n' "$xcode_build" >>"$GITHUB_OUTPUT"
fi
