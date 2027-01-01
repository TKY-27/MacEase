#!/usr/bin/env python3
"""Compute deterministic CI cache keys for dependencies and SwiftPM builds."""

from __future__ import annotations

import argparse
import hashlib
from pathlib import Path
import sys


ROOT = Path(__file__).resolve().parent.parent
CACHE_SCHEMA = "v2"
IGNORED_PARTS = {".build", ".git", "__pycache__"}
IGNORED_NAMES = {".DS_Store"}

COMPONENT_INPUTS: dict[str, tuple[str, ...]] = {
    "media-tools": (
        "Vendor/media-tools.lock",
        "Vendor/patches/lame-media-tools-export.patch",
        "Vendor/patches/quickjs-solver*",
        "scripts/build-media-tools.sh",
        "scripts/sign-bundled-code.sh",
        "scripts/verify-signing.py",
        "scripts/entitlements/*.plist",
        "scripts/verify-js-isolation.py",
        "Tests/JavaScriptIsolation/**",
        "docs/media-tools.md",
        "LICENSE",
    ),
    "toolkit": (
        "Vendor/AgeBridge/**",
        "Vendor/ai-audio.lock",
        "Vendor/upscaler.lock",
        "scripts/build-age.sh",
        "scripts/build-ai-audio.sh",
        "scripts/build-upscaler.sh",
        "scripts/build-upscaler.py",
        "scripts/sign-bundled-code.sh",
        "scripts/verify-signing.py",
        "scripts/entitlements/*.plist",
    ),
    "native-deps": (
        "Vendor/deps.lock",
        "Vendor/patches/**",
        "Vendor/JSONCompare/**",
        "Vendor/licenses/swift-corelibs-foundation/LICENSE",
        "Native/HatchZip/**",
        "scripts/build-deps.sh",
        "scripts/build-hatchzip.sh",
        "scripts/build-swiftoffice.sh",
        "scripts/sign-bundled-code.sh",
        "scripts/verify-signing.py",
        "scripts/entitlements/*.plist",
    ),
}

COMPONENT_EXCLUDES: dict[str, set[str]] = {
    "native-deps": {
        "Vendor/patches/lame-media-tools-export.patch",
        "Vendor/patches/quickjs-solver-only.patch",
        "Vendor/patches/quickjs-solver.c",
    },
}

SPM_MANIFEST_INPUTS = (
    "Packages/MacEaseKit/Package.swift",
    "Packages/MacEaseKit/Package.resolved",
)

SPM_SOURCE_INPUTS = (
    "Packages/MacEaseKit/Sources/**",
    "Packages/MacEaseKit/Tests/**",
)


def expand_patterns(root: Path, patterns: tuple[str, ...], excludes: set[str] | None = None) -> list[Path]:
    excluded = excludes or set()
    matched: set[Path] = set()
    for pattern in patterns:
        if pattern.endswith("/**"):
            base = root / pattern[:-3]
            candidates = base.rglob("*") if base.is_dir() else ()
        else:
            candidates = root.glob(pattern)
        entries = [
            path
            for path in candidates
            if path.is_file()
            and path.name not in IGNORED_NAMES
            and path.relative_to(root).as_posix() not in excluded
            and not any(part in IGNORED_PARTS for part in path.relative_to(root).parts)
        ]
        if not entries:
            raise RuntimeError(f"Cache key pattern matched no files: {pattern}")
        matched.update(entries)
    return sorted(matched, key=lambda path: path.relative_to(root).as_posix())


def hash_inputs(root: Path, patterns: tuple[str, ...], excludes: set[str] | None = None) -> str:
    digest = hashlib.sha256()
    for path in expand_patterns(root, patterns, excludes):
        relative = path.relative_to(root).as_posix()
        digest.update(relative.encode("utf-8"))
        digest.update(b"\0")
        with path.open("rb") as source:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                digest.update(chunk)
        digest.update(b"\0")
    return digest.hexdigest()


def compute_keys(root: Path, name: str, xcode_build: str) -> dict[str, str]:
    scope = f"{CACHE_SCHEMA}-{name}-{xcode_build}"
    hashes = {
        component: hash_inputs(root, patterns, COMPONENT_EXCLUDES.get(component))
        for component, patterns in COMPONENT_INPUTS.items()
    }
    manifest_hash = hash_inputs(root, SPM_MANIFEST_INPUTS)[:16]
    source_hash = hash_inputs(root, SPM_SOURCE_INPUTS)[:24]
    spm_prefix = f"{scope}-spm-{hashes['native-deps'][:16]}-{manifest_hash}-"
    return {
        "media-tools-key": f"{scope}-media-tools-{hashes['media-tools']}",
        "toolkit-key": f"{scope}-toolkit-{hashes['toolkit']}",
        "native-deps-key": f"{scope}-native-deps-{hashes['native-deps']}",
        "spm-prefix-key": spm_prefix,
        "spm-key": f"{spm_prefix}{source_hash}",
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--name", required=True)
    parser.add_argument("--xcode-build", required=True)
    parser.add_argument("--root", type=Path, default=ROOT)
    parser.add_argument("--github-output", type=Path)
    options = parser.parse_args()

    keys = compute_keys(options.root.resolve(), options.name, options.xcode_build)
    if options.github_output:
        with options.github_output.open("a", encoding="utf-8") as output:
            for key, value in keys.items():
                output.write(f"{key}={value}\n")
    for key, value in keys.items():
        print(f"{key}={value}")


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        sys.exit(f"error: {error}")
