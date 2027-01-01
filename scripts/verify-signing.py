#!/usr/bin/env python3
import argparse
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys


MACHO_HEADERS = {bytes.fromhex(header) for header in (
    "feedface", "cefaedfe", "feedfacf", "cffaedfe",
    "cafebabe", "bebafeca", "cafebabf", "bfbafeca",
)}
LIBRARY_VALIDATION = {"com.apple.security.cs.disable-library-validation": True}


def binaries(code_path):
    for binary in sorted(code_path.rglob("*") if code_path.is_dir() else [code_path]):
        if binary.is_symlink() or not binary.is_file():
            continue
        with binary.open("rb") as source:
            if source.read(4) in MACHO_HEADERS:
                yield binary


def expected_entitlements(binary, configuration):
    if binary.parent.name == "MacOS":
        if binary.name in ("MacEase", "MacEase Dev"):
            expected = {"com.apple.security.automation.apple-events": True}
        elif binary.name == "MacEaseFinderSync":
            folder = "MacEase Dev" if configuration == "Debug" else "MacEase"
            expected = {
                "com.apple.security.app-sandbox": True,
                "com.apple.security.temporary-exception.files.home-relative-path.read-only":
                    [f"/Library/Application Support/{folder}/"],
            }
        else:
            return {}
        if configuration == "Debug":
            expected["com.apple.security.get-task-allow"] = True
        return expected
    if binary.parent.name == "bin":
        if binary.parent.parent.name == "media-tools":
            if binary.name in ("ffmpeg", "ffprobe") or re.fullmatch(r"python3\.\d+", binary.name):
                return LIBRARY_VALIDATION
        if binary.parent.parent.name == "ai-audio" and binary.name in (
            "sherpa-onnx-offline-denoiser", "sherpa-onnx-offline-source-separation",
        ):
            return LIBRARY_VALIDATION
    return {}


def sign(binary, arguments):
    command = ["codesign", "--force", "--options", "runtime", "--timestamp=none", *arguments]
    if expected_entitlements(binary, "Release") == LIBRARY_VALIDATION:
        command.extend(["--entitlements", str(Path(__file__).parent / "entitlements/library-validation.plist")])
    subprocess.run([*command, str(binary)], check=True)


def audio_manifest(runtime, signed=()):
    manifest = runtime / "manifest.json"
    contents = json.loads(manifest.read_text())
    expected = contents["bundled_sha256"]
    for folder in ("bin", "lib", "models", "sources", "licenses"):
        for binary in (runtime / folder).iterdir():
            if binary.is_file() and str(binary.relative_to(runtime)) not in expected:
                raise ValueError(f"Missing audio digest: {binary}")
    for name, digest in expected.items():
        path = runtime / name
        if path.is_symlink() or not path.resolve().is_relative_to(runtime.resolve()):
            raise ValueError(f"Invalid audio manifest path: {name}")
        with path.open("rb") as source:
            checksum = hashlib.sha256()
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                checksum.update(chunk)
        if path in signed:
            expected[name] = checksum.hexdigest()
        elif checksum.hexdigest() != digest:
            raise ValueError(f"Audio manifest mismatch: {name}")
    if signed:
        manifest.write_text(json.dumps(contents, indent=2) + "\n")


def verify(binary, configuration, adhoc, pinned):
    signature = subprocess.run(
        ["codesign", "-d", "--verbose=4", "--entitlements", "-", "--xml", str(binary)],
        check=True, capture_output=True, text=True,
    )
    flags = next(line for line in signature.stderr.splitlines() if line.startswith("CodeDirectory "))
    if "runtime" not in flags:
        raise ValueError(f"Hardened Runtime missing: {binary}")
    if adhoc and "Signature=adhoc" not in signature.stderr:
        raise ValueError(f"Expected ad-hoc signature: {binary}")
    entitlements = plistlib.loads(signature.stdout.encode()) if signature.stdout.strip() else {}
    expected = expected_entitlements(binary, configuration)
    if plistlib.dumps(entitlements) != plistlib.dumps(expected):
        raise ValueError(f"Unexpected entitlements: {binary}: {entitlements}; expected {expected}")
    requirement = ['-R=certificate leaf = H"9082dc4834d061b107dee9605c0c7fbabb5ca3c7"'] if pinned else []
    subprocess.run(["codesign", "--verify", "--strict", *requirement, str(binary)],
                   check=True, capture_output=True, text=True)
    return flags, entitlements


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("code_path", type=Path)
    parser.add_argument("--configuration", choices=("Debug", "Release"), default="Release")
    parser.add_argument("--adhoc", action="store_true")
    parser.add_argument("--quiet", action="store_true")
    parser.add_argument("--pinned", action="store_true")
    parser.add_argument("--resign", nargs=argparse.REMAINDER)
    options = parser.parse_args()
    if not options.code_path.exists():
        raise ValueError(f"Missing bundled code: {options.code_path}")
    code = list(binaries(options.code_path))
    if not code:
        raise ValueError(f"No Mach-O code: {options.code_path}")
    resources = options.code_path
    if resources.suffix == ".app":
        resources = resources / "Contents/Resources"
    audio = resources / "ai-audio"
    if resources.name == "Resources":
        office = resources / "swiftoffice"
        if office not in code or not os.access(office, os.X_OK):
            raise ValueError(f"Missing executable SwiftOffice helper: {office}")
        audio_manifest(audio)
    for binary in code:
        if options.resign:
            sign(binary, options.resign)
        flags, entitlements = verify(binary, options.configuration, options.adhoc, options.pinned)
        if not options.quiet:
            print(f"{binary}: {flags}; entitlements={json.dumps(entitlements, sort_keys=True)}")
    if options.resign and resources.name == "Resources":
        audio_manifest(audio, set(code))
    if not options.quiet:
        print(f"Verified {len(code)} Mach-O signatures and entitlement sets.")


if __name__ == "__main__":
    try:
        main()
    except subprocess.CalledProcessError as error:
        sys.exit(error.stderr or str(error))
    except (OSError, ValueError, StopIteration) as error:
        sys.exit(str(error))
