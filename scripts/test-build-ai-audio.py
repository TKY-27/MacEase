#!/usr/bin/env python3
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile


SCRIPT = Path(__file__).with_name("build-ai-audio.sh").read_text()
PRELUDE = compile(
    SCRIPT.split("<<'PY'\n", 1)[1].split('\nfor name in ("models/spleeter-verified.json", "manifest.json"):', 1)[0],
    "build-ai-audio.sh asset preparation", "exec",
)


class AudioAssetTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="MacEase audio asset tests ")
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.cache = self.root / "Vendor/src/ai-audio"
        self.cache.mkdir(parents=True)
        self.source = self.root / "source.bin"
        self.source.write_bytes(b"complete pinned audio asset\n")
        self.archive = self.cache / "model.bin"
        self.entry = {
            "name": self.archive.name,
            "url": self.source.as_uri(),
            "sha256": hashlib.sha256(self.source.read_bytes()).hexdigest(),
        }

    def prepare(self):
        (self.root / "Vendor/ai-audio.lock").write_text(json.dumps({"assets": [self.entry]}))
        with patch.object(sys, "argv", ["build-ai-audio.sh", str(self.root)]):
            exec(PRELUDE, {"__name__": "__main__"})

    def normalized_asset(self, raw=b"license\r\n"):
        self.archive = self.cache / "library-LICENSE.txt"
        self.entry = {
            "name": self.archive.name,
            "archive": "notices.zip",
            "member": "LICENSE.txt",
            "normalization": "crlf-to-lf",
            "rawSha256": hashlib.sha256(raw).hexdigest(),
            "sha256": hashlib.sha256(b"license\n").hexdigest(),
        }
        with zipfile.ZipFile(self.cache / "notices.zip", "w") as package:
            package.writestr("LICENSE.txt", raw)

    def test_real_transfer_and_verified_cache_reuse(self):
        self.prepare()
        before = self.archive.stat().st_mtime_ns
        self.source.unlink()
        self.prepare()
        self.assertEqual(self.archive.stat().st_mtime_ns, before)
        self.assertEqual(hashlib.sha256(self.archive.read_bytes()).hexdigest(), self.entry["sha256"])

    def test_corrupt_transfer_leaves_cache_retryable(self):
        original = self.source.read_bytes()
        self.source.write_bytes(b"incomplete response")
        with self.assertRaisesRegex(RuntimeError, "Checksum mismatch"):
            self.prepare()
        self.assertFalse(self.archive.exists())
        self.source.write_bytes(original)
        self.prepare()
        self.assertEqual(self.archive.read_bytes(), original)

    def test_interrupted_transfer_leaves_cache_retryable(self):
        class InterruptedResponse(io.BytesIO):
            def read(self, size=-1):
                if self.tell():
                    raise OSError("connection interrupted")
                return super().read(size)

        with patch("urllib.request.urlopen", return_value=InterruptedResponse(b"partial response")):
            with self.assertRaisesRegex(OSError, "connection interrupted"):
                self.prepare()
        self.assertFalse(self.archive.exists())
        self.prepare()
        self.assertEqual(self.archive.read_bytes(), self.source.read_bytes())

    def test_invalid_existing_cache_is_not_overwritten(self):
        self.archive.write_bytes(b"changed cached bytes")
        with self.assertRaisesRegex(RuntimeError, "Checksum mismatch"):
            self.prepare()
        self.assertEqual(self.archive.read_bytes(), b"changed cached bytes")

    def test_checksum_read_failure_leaves_cache_retryable(self):
        with patch("hashlib.file_digest", side_effect=OSError("checksum read failed")):
            with self.assertRaisesRegex(OSError, "checksum read failed"):
                self.prepare()
        self.assertFalse(self.archive.exists())
        self.prepare()
        self.assertEqual(self.archive.read_bytes(), self.source.read_bytes())

    def test_promotion_failure_preserves_existing_license(self):
        self.normalized_asset()
        self.archive.write_bytes(b"license\n")
        with patch.object(Path, "replace", side_effect=OSError("rename failed")):
            with self.assertRaisesRegex(OSError, "rename failed"):
                self.prepare()
        self.assertEqual(self.archive.read_bytes(), b"license\n")

    def test_normalized_license_is_verified_and_copied(self):
        self.normalized_asset()
        self.prepare()
        self.assertEqual(self.archive.read_bytes(), b"license\n")
        bundled = self.root / "Vendor/build/ai-audio/licenses" / self.archive.name
        self.assertEqual(bundled.read_bytes(), self.archive.read_bytes())

    def test_invalid_normalized_member_preserves_verified_cache(self):
        self.normalized_asset(raw=b"different license\r\n")
        self.archive.write_bytes(b"license\n")
        with self.assertRaisesRegex(RuntimeError, "Checksum mismatch"):
            self.prepare()
        self.assertEqual(self.archive.read_bytes(), b"license\n")

    def test_raw_checksum_and_normalization_failures_preserve_cache(self):
        for field, value, message in (
            ("rawSha256", "0" * 64, "Archive member checksum mismatch"),
            ("normalization", "unknown", "Unsupported normalization"),
        ):
            with self.subTest(field=field):
                self.normalized_asset()
                self.archive.write_bytes(b"license\n")
                self.entry[field] = value
                with self.assertRaisesRegex(RuntimeError, message):
                    self.prepare()
                self.assertEqual(self.archive.read_bytes(), b"license\n")


if __name__ == "__main__":
    unittest.main()
