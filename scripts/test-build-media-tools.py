#!/usr/bin/env python3
import hashlib
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("build-media-tools.sh").read_text()
FETCH = SCRIPT[SCRIPT.index("\nfield()"):SCRIPT.index("\nunpack()")]
PAYLOAD = b"complete pinned source\n"


class MediaDownloadTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="MacEase media ")
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.cache = self.root / "cache"
        self.cache.mkdir()
        self.archive = self.cache / "fixture-source.tar"
        self.source = self.root / "source.tar"
        self.source.write_bytes(PAYLOAD)
        self.digest = hashlib.sha256(PAYLOAD).hexdigest()
        self.lock = self.root / "media-tools.lock"
        self.lock.write_text(f"fixture 1 MIT {self.digest} {self.source.as_uri()} -\n")

    def fetch(self):
        return subprocess.run(
            ["/bin/bash", "-c", 'set -euo pipefail\narchives="$1"\nlock="$2"\n'
             + FETCH + '\narchive="$(fetch fixture)"\nprintf "%s\\n" "$archive"\n',
             "fetch", str(self.cache), str(self.lock)],
            env=dict(os.environ, PATH=str(self.root) + os.pathsep + os.environ["PATH"]),
            capture_output=True, text=True, timeout=10,
        )

    def command(self, name, body):
        executable = self.root / name
        executable.write_text("#!/bin/bash\nset -eu\n" + body)
        executable.chmod(0o755)
        self.addCleanup(executable.unlink, missing_ok=True)
        return executable

    def assert_verified(self):
        result = self.fetch()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(self.archive))
        self.assertEqual(list(self.cache.iterdir()), [self.archive])
        self.assertEqual(self.archive.read_bytes(), PAYLOAD)

    def test_verified_cache_is_reused_and_corruption_is_rejected(self):
        self.assert_verified()
        before = self.archive.stat().st_mtime_ns
        self.source.unlink()
        self.assert_verified()
        self.assertEqual(self.archive.stat().st_mtime_ns, before)
        self.archive.write_bytes(b"altered cache")
        result = self.fetch()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SHA-256 mismatch", result.stderr)
        self.assertEqual(self.archive.read_bytes(), b"altered cache")

    def test_corrupt_or_failed_transfer_leaves_cache_retryable(self):
        for payload, status in (("partial", 18), (PAYLOAD.decode(), 18), ("corrupt", 0)):
            with self.subTest(payload=payload, status=status):
                self.archive.unlink(missing_ok=True)
                curl = self.command("curl", 'while [[ "$1" != --output ]]; do shift; done\n'
                                    + f"printf '%s' {shlex.quote(payload)} > \"$2\"\nexit {status}\n")
                result = self.fetch()
                self.assertEqual(result.returncode, status or 1, result.stderr)
                self.assertEqual(list(self.cache.iterdir()), [])
                curl.unlink()
                self.assert_verified()

    def test_lock_hash_and_rename_failures_do_not_publish(self):
        for name, body in (
            ("awk", f'{shlex.quote(shutil.which("awk"))} "$@"\nexit 73\n'),
            ("shasum", f"printf '%s  -\\n' {self.digest}\nexit 73\n"),
            ("mv", "exit 73\n"),
        ):
            with self.subTest(command=name):
                executable = self.command(name, body)
                result = self.fetch()
                self.assertEqual(result.returncode, 73, result.stderr)
                self.assertEqual(list(self.cache.iterdir()), [])
                executable.unlink()


if __name__ == "__main__":
    unittest.main()
