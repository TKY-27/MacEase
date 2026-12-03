#!/usr/bin/env python3
import hashlib
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest


REPOSITORY = Path(__file__).resolve().parent.parent
BUILD = (REPOSITORY / "scripts/build-media-tools.sh").read_text()
PACKAGE = (REPOSITORY / "scripts/make-dmg.sh").read_text()


class MediaSourceTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="MacEase source integrity tests ")
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.runtime = self.root / "Vendor/build/media-tools"
        (self.runtime / "bin").mkdir(parents=True)
        self.source = self.root / "Vendor/build/media-tools-sources.tar.xz"
        self.source.write_bytes(b"verified corresponding source fixture")
        self.digest = hashlib.sha256(self.source.read_bytes()).hexdigest()
        self.record = self.source.with_name(self.source.name + ".sha256")
        self.record.write_text(self.digest + "\n")
        self.dist = self.root / "dist"
        self.dist.mkdir()
        self.destination = self.dist / "MacEase-1.0-media-tools-sources.tar.xz"
        self.checksum = self.destination.with_name(self.destination.name + ".sha256")
        self.commands = self.root / "bin"
        self.commands.mkdir()
        self.environment = dict(
            os.environ, root=str(self.root), runtime=str(self.runtime), dist=str(self.dist),
            app_name="MacEase", version="1.0", dmg_name="MacEase-1.0.dmg",
            source_archive=str(self.source), source_checksum=str(self.record), stamp="successful-inputs",
            stamp_file=str(self.runtime / ".stamp"),
            PATH=str(self.commands) + os.pathsep + os.environ["PATH"],
        )

    def run_shell(self, contents):
        return subprocess.run(
            ["/bin/bash", "-c", "set -euo pipefail\n" + contents],
            env=self.environment, capture_output=True, text=True, timeout=10,
        )

    def package(self):
        return self.run_shell(PACKAGE[PACKAGE.index('\nsource_name='):])

    def command(self, name, body):
        executable = self.commands / name
        executable.write_text("#!/bin/bash\nset -eu\n" + body)
        executable.chmod(0o755)

    def assert_not_published(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse(self.destination.exists())
        self.assertFalse(self.checksum.exists())

    def test_valid_copy_has_matching_release_checksum(self):
        result = self.package()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.destination.read_bytes(), self.source.read_bytes())
        result = subprocess.run(
            ["shasum", "-a", "256", "-c", self.checksum.name], cwd=self.dist,
            capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_corrupt_source_preserves_previous_release_artifacts(self):
        self.destination.write_bytes(b"previous release sources")
        self.checksum.write_bytes(b"previous release checksum")
        for contents in (b"", b"x" * self.source.stat().st_size, b"truncated"):
            with self.subTest(length=len(contents)):
                self.source.write_bytes(contents)
                result = self.package()
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual(self.destination.read_bytes(), b"previous release sources")
                self.assertEqual(self.checksum.read_bytes(), b"previous release checksum")
                self.assertFalse(self.destination.with_name(self.destination.name + ".part").exists())

    def test_copy_is_verified_after_transfer(self):
        self.command("cp", 'printf "corrupted copy" > "$2"\n')
        self.assert_not_published(self.package())

    def test_missing_or_invalid_record_is_rejected(self):
        self.record.unlink()
        self.assert_not_published(self.package())
        for record in ("", self.digest + "\nextra record\n", "0" * 64):
            with self.subTest(record=record):
                self.record.write_text(record)
                self.assert_not_published(self.package())

    def test_copy_and_hash_failures_are_reported(self):
        for command in ("cp", "shasum"):
            with self.subTest(command=command):
                self.command(command, "exit 73\n")
                result = self.package()
                self.assertEqual(result.returncode, 73, result.stdout + result.stderr)
                self.assert_not_published(result)
                (self.commands / command).unlink()

    def test_build_records_digest_before_success_stamp(self):
        tail = BUILD[BUILD.index('\nmv "$source_archive.part" "$source_archive"'):]
        partial = self.source.with_name(self.source.name + ".part")
        partial.write_bytes(self.source.read_bytes())
        self.record.unlink()
        result = self.run_shell(tail)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.record.read_text(), self.digest + "\n")
        self.assertEqual((self.runtime / ".stamp").read_text(), "successful-inputs\n")

    def test_hash_failure_cannot_record_build_success(self):
        partial = self.source.with_name(self.source.name + ".part")
        partial.write_bytes(self.source.read_bytes())
        self.command("shasum", "exit 74\n")
        result = self.run_shell(BUILD[BUILD.index('\nmv "$source_archive.part" "$source_archive"'):])
        self.assertEqual(result.returncode, 74, result.stdout + result.stderr)
        self.assertFalse((self.runtime / ".stamp").exists())

    def test_cache_requires_build_digest_without_rehashing_sources(self):
        for relative in (
            "Vendor/media-tools.lock", "scripts/sign-bundled-code.sh", "scripts/verify-signing.py",
            "scripts/entitlements/library-validation.plist", "docs/media-tools.md",
            "Vendor/patches/lame-media-tools-export.patch", "Vendor/patches/quickjs-solver-only.patch",
            "Vendor/patches/quickjs-solver.c", "scripts/verify-js-isolation.py",
            "Tests/JavaScriptIsolation/capabilities.js", "LICENSE",
        ):
            destination = self.root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(REPOSITORY / relative, destination)
        driver = self.root / "scripts/build-media-tools.sh"
        driver.write_text(BUILD[:BUILD.index('\n[[ "$(uname -m)"')]
            + '\nprintf "%s\\n" "$stamp" > "$stamp_file"\nexit 42\n')
        for name in ("python3", "qjs", "ffmpeg", "ffprobe"):
            binary = self.runtime / "bin" / name
            binary.write_text("#!/bin/sh\nexit 0\n")
            binary.chmod(0o755)

        def invoke():
            return subprocess.run(["/bin/bash", str(driver)], env=self.environment,
                capture_output=True, text=True, timeout=10)

        self.assertEqual(invoke().returncode, 42)
        self.assertEqual(invoke().returncode, 0)
        self.source.write_bytes(b"corruption checked at packaging")
        self.assertEqual(invoke().returncode, 0)
        self.record.unlink()
        self.assertEqual(invoke().returncode, 42)


if __name__ == "__main__":
    unittest.main()
