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
    SCRIPT.split("<<'PY'\n", 1)[1].split('\nfor name in ("models/spleeter-verified.json",', 1)[0],
    "build-ai-audio.sh", "exec",
)
PAYLOAD = b"pinned audio asset\n"
LICENSE = b"license\n"


class InterruptedResponse(io.BytesIO):
    def read(self, size=-1):
        if self.tell():
            raise OSError("connection interrupted")
        return super().read(size)


class AudioAssetTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="MacEase audio ")
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        self.cache = self.root / "Vendor/src/ai-audio"
        self.cache.mkdir(parents=True)
        self.source = self.root / "source.bin"
        self.source.write_bytes(PAYLOAD)
        self.archive = self.cache / "model.bin"
        self.entry = {
            "name": self.archive.name,
            "url": self.source.as_uri(),
            "sha256": hashlib.sha256(PAYLOAD).hexdigest(),
        }

    def prepare(self):
        (self.root / "Vendor/ai-audio.lock").write_text(json.dumps({"assets": [self.entry]}))
        with patch.object(sys, "argv", ["build-ai-audio.sh", str(self.root)]):
            exec(PRELUDE, {})

    def test_transfer_retry_and_verified_cache_reuse(self):
        self.source.write_bytes(b"corrupt response")
        with self.assertRaisesRegex(RuntimeError, "Checksum mismatch"):
            self.prepare()
        self.assertEqual(list(self.cache.iterdir()), [])
        self.source.write_bytes(PAYLOAD)
        self.prepare()
        before = self.archive.stat().st_mtime_ns
        self.source.unlink()
        self.prepare()
        self.assertEqual(self.archive.stat().st_mtime_ns, before)
        self.assertEqual(self.archive.read_bytes(), PAYLOAD)
        self.archive.write_bytes(b"altered cache")
        with self.assertRaisesRegex(RuntimeError, "Checksum mismatch"):
            self.prepare()
        self.assertEqual(self.archive.read_bytes(), b"altered cache")

    def test_interrupted_transfer_and_hash_failure_leave_cache_retryable(self):
        for target, failure, message in (
            ("urllib.request.urlopen", {"return_value": InterruptedResponse(b"partial")}, "connection interrupted"),
            ("hashlib.file_digest", {"side_effect": OSError("checksum read failed")}, "checksum read failed"),
        ):
            with self.subTest(target=target):
                self.archive.unlink(missing_ok=True)
                with patch(target, **failure), self.assertRaisesRegex(OSError, message):
                    self.prepare()
                self.assertEqual(list(self.cache.iterdir()), [])
                self.prepare()
                self.assertEqual(self.archive.read_bytes(), PAYLOAD)

    def test_normalized_license_preserves_verified_cache_on_failure(self):
        raw = b"license\r\n"
        self.archive = self.cache / "library-LICENSE.txt"
        self.entry = {
            "name": self.archive.name, "archive": "notices.zip", "member": "LICENSE.txt",
            "normalization": "crlf-to-lf", "rawSha256": hashlib.sha256(raw).hexdigest(),
            "sha256": hashlib.sha256(LICENSE).hexdigest(),
        }
        with zipfile.ZipFile(self.cache / "notices.zip", "w") as package:
            package.writestr("LICENSE.txt", raw)
        self.prepare()
        bundled = self.root / "Vendor/build/ai-audio/licenses" / self.archive.name
        self.assertEqual(bundled.read_bytes(), LICENSE)
        for field, value, message in (
            ("rawSha256", "0" * 64, "Archive member checksum mismatch"),
            ("normalization", "unknown", "Unsupported normalization"),
        ):
            with self.subTest(field=field), patch.dict(self.entry, {field: value}):
                with self.assertRaisesRegex(RuntimeError, message):
                    self.prepare()
                self.assertEqual(self.archive.read_bytes(), LICENSE)
        with self.subTest(operation="rename"), patch.object(Path, "replace", side_effect=OSError("rename failed")):
            with self.assertRaisesRegex(OSError, "rename failed"):
                self.prepare()
            self.assertEqual(self.archive.read_bytes(), LICENSE)
        changed = b"other license\r\n"
        with zipfile.ZipFile(self.cache / "notices.zip", "w") as package:
            package.writestr("LICENSE.txt", changed)
        self.entry["rawSha256"] = hashlib.sha256(changed).hexdigest()
        with self.assertRaisesRegex(RuntimeError, "Checksum mismatch"):
            self.prepare()
        self.assertEqual(self.archive.read_bytes(), LICENSE)
        self.assertEqual(bundled.read_bytes(), LICENSE)


if __name__ == "__main__":
    unittest.main()
