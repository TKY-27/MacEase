#!/usr/bin/env python3
import hashlib
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("build-media-tools.sh").read_text()


class MediaDownloadTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="MacEase media download tests ")
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.cache = self.root / "cache"
        self.cache.mkdir()
        self.source = self.root / "source.tar"
        self.source.write_bytes(b"complete pinned source\n")
        self.expected = hashlib.sha256(self.source.read_bytes()).hexdigest()
        self.lock = self.root / "media-tools.lock"
        self.lock.write_text(f"fixture 1 MIT {self.expected} {self.source.as_uri()} -\n")
        self.archive = self.cache / "fixture-source.tar"
        self.partial = self.cache / "fixture-source.tar.part"
        self.commands = self.root / "bin"
        self.commands.mkdir()
        self.driver = self.root / "fetch.sh"
        field = re.search(r"(?m)^field\(\) \{.*$", SCRIPT).group()
        fetch = re.search(r"(?ms)^fetch\(\) \{\n.*?^\}", SCRIPT).group()
        self.driver.write_text(
            'set -euo pipefail\narchives="$1"\nlock="$2"\n' + field + "\n" + fetch
            + '\narchive="$(fetch fixture)"\nprintf "%s\\n" "$archive"\n'
        )

    def invoke(self):
        return subprocess.run(
            ["/bin/bash", str(self.driver), str(self.cache), str(self.lock)],
            env=dict(os.environ, PATH=str(self.commands) + os.pathsep + os.environ["PATH"]),
            capture_output=True, text=True, timeout=10,
        )

    def command(self, name, body):
        executable = self.commands / name
        executable.write_text("#!/bin/bash\nset -eu\n" + body)
        executable.chmod(0o755)
        return executable

    def assert_success(self):
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(result.stdout.strip(), str(self.archive))
        self.assertEqual(hashlib.sha256(self.archive.read_bytes()).hexdigest(), self.expected)

    def test_real_download_and_cached_reuse(self):
        self.partial.write_text("stale interrupted transfer")
        self.assert_success()
        self.assertFalse(self.partial.exists())
        before = self.archive.stat().st_mtime_ns
        self.source.unlink()
        self.assert_success()
        self.assertEqual(self.archive.stat().st_mtime_ns, before)

    def test_failed_or_corrupt_transfer_can_retry(self):
        for payload, status in (("partial", 18), ("complete pinned source\\n", 18), ("corrupt", 0)):
            with self.subTest(payload=payload, status=status):
                self.archive.unlink(missing_ok=True)
                curl = self.command("curl", 'while [[ "$1" != --output ]]; do shift; done\n'
                    + f"printf '%b' {shlex.quote(payload)} > \"$2\"\nexit {status}\n")
                result = self.invoke()
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertFalse(self.archive.exists())
                curl.unlink()
                self.assert_success()

    def test_invalid_existing_cache_is_rejected_without_overwrite(self):
        self.archive.write_bytes(b"altered cache")
        result = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SHA-256 mismatch", result.stderr)
        self.assertEqual(self.archive.read_bytes(), b"altered cache")
        self.assertFalse(self.partial.exists())

    def test_hash_failure_is_not_successful_even_with_matching_output(self):
        self.command("shasum", f"printf '%s  ignored\\n' {self.expected}\nexit 73\n")
        result = self.invoke()
        self.assertEqual(result.returncode, 73, result.stdout + result.stderr)
        self.assertFalse(self.archive.exists())

    def test_rename_failure_is_reported(self):
        self.command("mv", "exit 74\n")
        result = self.invoke()
        self.assertEqual(result.returncode, 74, result.stdout + result.stderr)
        self.assertFalse(self.archive.exists())

    def test_lock_read_failure_stops_before_download(self):
        awk = shlex.quote(shutil.which("awk"))
        self.command("awk", f"{awk} \"$@\"\nexit 75\n")
        result = self.invoke()
        self.assertEqual(result.returncode, 75, result.stdout + result.stderr)
        self.assertFalse(self.archive.exists())
        self.assertFalse(self.partial.exists())


if __name__ == "__main__":
    unittest.main()
