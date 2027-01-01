#!/usr/bin/env bash
set -euo pipefail

missing=()
for tool in "$@"; do
    if command -v "$tool" >/dev/null 2>&1; then
        continue
    fi
    case "$tool" in
        cargo) missing+=(rust) ;;
        python3.11) missing+=(python@3.11) ;;
        xcodegen|cmake|meson|ninja|pkg-config|go) missing+=("$tool") ;;
        *) echo "error: unsupported tool: $tool" >&2; exit 1 ;;
    esac
done

if (( ${#missing[@]} > 0 )); then
    HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install "${missing[@]}"
fi
