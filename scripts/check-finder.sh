#!/bin/bash
set -euo pipefail

cd "$(dirname "$0")/.."
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
compiler=(swiftc -swift-version 6 -warnings-as-errors -target arm64-apple-macos26.0)
catalog=()
while IFS= read -r -d '' source; do
    catalog+=("$source")
done < <(find Packages/MacEaseKit/Sources/MenuCatalog -name '*.swift' -print0)
"${compiler[@]}" -emit-imported-modules "${catalog[@]}" > "$scratch/imports"
while read -r module; do
    case "$module" in
        Foundation|CryptoKit|Security) ;;
        *) echo "error: MenuCatalog cannot import $module (SPEC §3.1)" >&2; exit 1 ;;
    esac
done < "$scratch/imports"
"${compiler[@]}" -emit-module -module-name MenuCatalog "${catalog[@]}" -o "$scratch/MenuCatalog.swiftmodule"
"${compiler[@]}" -typecheck -I "$scratch" FinderSync/*.swift Tests/FinderSync/Actions.swift
