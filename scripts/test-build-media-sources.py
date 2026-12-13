#!/usr/bin/env python3
import hashlib
import os
from pathlib import Path
import subprocess
import tarfile
import tempfile
import unittest


SCRIPTS = Path(__file__).resolve().parent
BUILD = (SCRIPTS / "build-media-tools.sh").read_text()
PACKAGE = (SCRIPTS / "make-dmg.sh").read_text()
BUILD_TAIL = BUILD.split('cp "$root/docs/media-tools.md" "$source_bundle/docs/"', 1)[1]
PACKAGE_TAIL = PACKAGE[PACKAGE.index("\nsource_name="):]


class MediaSourceTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="MacEase sources ")
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.runtime = self.root / "Vendor/build/media-tools"
        (self.runtime / "bin").mkdir(parents=True)
        self.source = self.runtime.parent / "media-tools-sources.tar.xz"
        self.record = self.source.with_suffix(".xz.sha256")
        self.stamp = self.runtime / ".stamp"
        self.bundle = self.root / "source-bundle"
        self.bundle.mkdir()
        (self.bundle / "LICENSE").write_text("fixture license\n")
        with tarfile.open(self.source, "w:xz") as archive:
            archive.add(self.bundle / "LICENSE", "LICENSE")
        self.original = self.source.read_bytes()
        self.digest = hashlib.sha256(self.original).hexdigest()
        self.record.write_text(self.digest + "\n")
        self.dist = self.root / "dist"
        self.dist.mkdir()
        self.release = self.dist / "MacEase-1.0-media-tools-sources.tar.xz"
        self.checksum = self.release.with_suffix(".xz.sha256")
        self.release.write_bytes(b"previous release archive")
        self.checksum.write_bytes(b"previous release checksum")
        self.commands = self.root / "bin"
        self.commands.mkdir()
        self.environment = dict(
            os.environ, root=str(self.root), runtime=str(self.runtime), dist=str(self.dist),
            app_name="MacEase", version="1.0", dmg_name="MacEase-1.0.dmg",
            source_bundle=str(self.bundle), source_archive=str(self.source), source_checksum=str(self.record),
            stamp="built", stamp_file=str(self.stamp),
            PATH=str(self.commands) + os.pathsep + os.environ["PATH"],
        )

    def shell(self, contents):
        return subprocess.run(
            ["/bin/bash", "-c", "set -euo pipefail\n" + contents], env=self.environment,
            capture_output=True, text=True, timeout=10,
        )

    def command(self, path, body):
        path.write_text("#!/bin/bash\nset -eu\n" + body)
        path.chmod(0o755)

    def assert_rejected(self, status=1):
        result = self.shell(PACKAGE_TAIL)
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        self.assertEqual(self.release.read_bytes(), b"previous release archive")
        self.assertEqual(self.checksum.read_bytes(), b"previous release checksum")
        self.assertEqual(set(self.dist.iterdir()), {self.release, self.checksum})

    def test_verified_copy_keeps_release_checksum_format(self):
        result = self.shell(PACKAGE_TAIL)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.release.read_bytes(), self.original)
        self.assertEqual(self.checksum.read_text(), f"{self.digest}  {self.release.name}\n")

    def test_changed_archive_or_missing_and_malformed_digest_preserves_release(self):
        for contents in (b"", self.original[:-1], self.original[:-1] + b"x"):
            with self.subTest(length=len(contents)):
                self.source.write_bytes(contents)
                self.assert_rejected()
        self.source.write_bytes(self.original)
        self.record.unlink()
        self.assert_rejected()
        for record in ("", self.digest + "\n\n", "0" * 64 + "\n"):
            with self.subTest(record=record):
                self.record.write_text(record)
                self.assert_rejected()

    def test_corrupted_copy_and_copy_or_hash_errors_preserve_release(self):
        for name, body, status in (
            ("cp", 'printf "corrupt copy" > "$2"\n', 1),
            ("cp", 'printf "partial copy" > "$2"\nexit 73\n', 73),
            ("shasum", "exit 74\n", 74),
        ):
            with self.subTest(command=name, status=status):
                executable = self.commands / name
                self.command(executable, body)
                try:
                    self.assert_rejected(status)
                finally:
                    executable.unlink()

    def test_build_records_digest_and_stamp_only_after_success(self):
        executable = self.commands / "shasum"
        self.command(executable, "exit 74\n")
        result = self.shell(BUILD_TAIL)
        self.assertEqual(result.returncode, 74, result.stderr)
        self.assertFalse(self.stamp.exists())
        self.assertEqual(self.source.read_bytes(), self.original)
        self.assertEqual(self.record.read_text(), self.digest + "\n")
        self.assertEqual(set(self.runtime.parent.iterdir()), {self.runtime, self.source, self.record})
        executable.unlink()
        result = self.shell(BUILD_TAIL)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.record.read_text(), hashlib.sha256(self.source.read_bytes()).hexdigest() + "\n")
        self.assertEqual(self.stamp.read_text(), "built\n")

    def test_source_archive_excludes_local_metadata(self):
        license_path = self.bundle / "LICENSE"
        subprocess.run(["/usr/bin/xattr", "-w", "com.example.macease.source", "private", license_path], check=True)
        result = self.shell(BUILD_TAIL)
        self.assertEqual(result.returncode, 0, result.stderr)
        with tarfile.open(self.source, "r:xz") as archive:
            self.assertEqual({entry.name for entry in archive}, {".", "./LICENSE"})
            for entry in archive:
                self.assertEqual((entry.uid, entry.gid, entry.uname, entry.gname), (0, 0, "", ""))
                self.assertFalse(any("xattr" in key.lower() for key in entry.pax_headers))
            self.assertEqual(archive.extractfile("./LICENSE").read(), license_path.read_bytes())

    def test_cache_requires_digest_record_without_hashing_archive(self):
        driver = self.root / "scripts/build-media-tools.sh"
        driver.parent.mkdir()
        driver.write_text(BUILD[:BUILD.index('\n[[ "$(uname -m)"')]
                          + '\nprintf "%s\\n" "$stamp" > "$stamp_file"\nexit 42\n')
        self.command(self.commands / "cat", 'if [[ $# == 1 ]]; then exec /bin/cat "$@"; fi\nprintf "inputs\\n"\n')
        for name in ("python3", "qjs", "ffmpeg", "ffprobe"):
            self.command(self.runtime / "bin" / name, "exit 0\n")
        def invoke():
            result = subprocess.run(
                ["/bin/bash", str(driver)], env=self.environment, capture_output=True, text=True, timeout=10,
            )
            return result.returncode

        self.assertEqual(invoke(), 42)
        self.assertEqual(invoke(), 0)
        self.source.write_bytes(b"corruption checked at packaging")
        self.assertEqual(invoke(), 0)
        self.record.unlink()
        self.assertEqual(invoke(), 42)


if __name__ == "__main__":
    unittest.main()
