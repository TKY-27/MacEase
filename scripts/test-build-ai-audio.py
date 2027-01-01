#!/usr/bin/env python3
import hashlib
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
import zipfile


SCRIPTS = Path(__file__).resolve().parent
SCRIPT = (SCRIPTS / "build-ai-audio.sh").read_text()
SIGN_BUNDLED = SCRIPTS / "sign-bundled-code.sh"
VERIFY_SIGNING = SCRIPTS / "verify-signing.py"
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


class AudioSigningManifestTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="MacEase signing ")
        self.addCleanup(workspace.cleanup)
        self.app = Path(workspace.name) / "MacEase.app"
        self.resources = self.app / "Contents/Resources"
        self.runtime = self.resources / "ai-audio"
        for folder in ("bin", "lib", "models", "sources", "licenses"):
            (self.runtime / folder).mkdir(parents=True)
        self.executable = self.runtime / "bin/sherpa-onnx-offline-denoiser"
        self.library = self.runtime / "lib/libonnxruntime.dylib"
        subprocess.run(
            ["/usr/bin/cc", "-x", "c", "-", "-o", str(self.executable)],
            input=b'const char marker[] = "MACEASE_AUDIO_TEST"; int main(void) { return marker[0] == 0; }\n',
            check=True, capture_output=True,
        )
        subprocess.run(
            ["/usr/bin/cc", "-dynamiclib", "-x", "c", "-", "-o", str(self.library)],
            input=b"int audio_symbol(void) { return 0; }\n", check=True, capture_output=True,
        )
        self.office = self.resources / "swiftoffice"
        shutil.copy(self.executable, self.office)
        self.model = self.runtime / "models/gtcrn.onnx"
        self.source_archive = self.runtime / "sources/source.tar"
        self.license_file = self.runtime / "licenses/LICENSE.txt"
        self.notices = self.runtime / "THIRD_PARTY_NOTICES.txt"
        self.model.write_bytes(b"pinned model weights\n")
        self.source_archive.write_bytes(b"corresponding source\n")
        self.license_file.write_bytes(LICENSE)
        self.notices.write_bytes(b"third-party notices\n")
        self.manifest = self.runtime / "manifest.json"
        self.write_manifest()

    @staticmethod
    def sha256(path):
        return hashlib.sha256(path.read_bytes()).hexdigest()

    def manifest_digests(self):
        return json.loads(self.manifest.read_text())["bundled_sha256"]

    def write_manifest(self, extras=None):
        tracked = (
            self.executable, self.library, self.model,
            self.source_archive, self.license_file, self.notices,
        )
        digests = {str(path.relative_to(self.runtime)): self.sha256(path) for path in tracked}
        if extras:
            digests.update(extras)
        self.manifest.write_text(json.dumps({"inputs": {}, "bundled_sha256": digests}, indent=2) + "\n")

    def resign(self, *sign_args):
        return subprocess.run(
            [str(SIGN_BUNDLED), str(self.resources), *sign_args],
            capture_output=True, text=True, timeout=30,
        )

    def verify(self, *flags, target=None):
        return subprocess.run(
            [sys.executable, str(VERIFY_SIGNING), str(target or self.app), "--configuration", "Release", *flags],
            capture_output=True, text=True, timeout=30,
        )

    def test_adhoc_resign_updates_macho_digests_and_rejects_pinned(self):
        before = self.manifest_digests()
        result = self.resign("--force", "--timestamp=none", "--sign", "-")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        after = self.manifest_digests()
        for key, binary in (
            ("bin/sherpa-onnx-offline-denoiser", self.executable),
            ("lib/libonnxruntime.dylib", self.library),
        ):
            actual = self.sha256(binary)
            self.assertNotEqual(actual, before[key])
            self.assertEqual(after[key], actual)
        for key in (
            "models/gtcrn.onnx", "sources/source.tar",
            "licenses/LICENSE.txt", "THIRD_PARTY_NOTICES.txt",
        ):
            self.assertEqual(after[key], before[key])

        verified = self.verify("--adhoc")
        self.assertEqual(verified.returncode, 0, verified.stdout + verified.stderr)

        stamp_before = self.manifest.stat().st_mtime_ns
        cached = self.resign("--sign", "-")
        self.assertEqual(cached.returncode, 0, cached.stdout + cached.stderr)
        self.assertIn("up to date", cached.stdout)
        self.assertEqual(self.manifest.stat().st_mtime_ns, stamp_before)

        pinned = self.verify("--pinned")
        self.assertNotEqual(pinned.returncode, 0)
        self.assertIn("failed to satisfy", pinned.stderr)

    def test_missing_or_nonexecutable_office_helper_is_rejected(self):
        self.office.chmod(0o644)
        for state in ("not executable", "missing"):
            with self.subTest(state=state):
                if state == "missing":
                    self.office.unlink()
                for result in (self.verify("--adhoc"), self.resign("--sign", "-")):
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("Missing executable SwiftOffice helper", result.stderr)

    def test_corrupted_or_untracked_audio_files_are_rejected(self):
        original_executable = self.executable.read_bytes()
        original_library = self.library.read_bytes()
        original_manifest = self.manifest.read_text()
        self.executable.write_bytes(original_executable + b"\x00")
        rejected = self.resign("--sign", "-")
        self.assertNotEqual(rejected.returncode, 0)
        self.assertIn("Audio manifest mismatch", rejected.stderr)
        self.assertEqual(self.manifest.read_text(), original_manifest)
        self.assertEqual(self.executable.read_bytes(), original_executable + b"\x00")
        self.assertEqual(self.library.read_bytes(), original_library)

        self.executable.write_bytes(original_executable)
        signed = self.resign("--sign", "-")
        self.assertEqual(signed.returncode, 0, signed.stdout + signed.stderr)
        signed_manifest = self.manifest.read_text()

        original_model = self.model.read_bytes()
        self.model.write_bytes(b"tampered weights\n")
        for result in (self.verify("--adhoc"), self.resign("--sign", "-")):
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Audio manifest mismatch", result.stderr)
        self.assertEqual(self.manifest.read_text(), signed_manifest)
        self.model.write_bytes(original_model)

        extra = self.runtime / "models/untracked.onnx"
        extra.write_bytes(b"unexpected\n")
        for result in (self.verify("--adhoc"), self.resign("--sign", "-")):
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("Missing audio digest", result.stderr)
        extra.unlink()

        self.model.unlink()
        self.model.symlink_to(self.notices)
        symlink_check = self.verify("--adhoc")
        self.assertNotEqual(symlink_check.returncode, 0)
        self.assertIn("Invalid audio manifest path", symlink_check.stderr)
        self.model.unlink()
        self.model.write_bytes(original_model)

        outside = self.resources / "outside.txt"
        outside.write_bytes(b"escape\n")
        self.write_manifest(extras={"../outside.txt": self.sha256(outside)})
        escape_check = self.verify("--adhoc")
        self.assertNotEqual(escape_check.returncode, 0)
        self.assertIn("Invalid audio manifest path", escape_check.stderr)
        self.manifest.write_text(signed_manifest)

        # Forged manifest must not bypass strict codesign.
        tampered = self.executable.read_bytes().replace(b"MACEASE_AUDIO_TEST", b"MACEASE_AUDIO_FAIL", 1)
        self.assertNotEqual(tampered, self.executable.read_bytes())
        self.executable.write_bytes(tampered)
        self.write_manifest()
        strict_check = self.verify("--adhoc")
        self.assertNotEqual(strict_check.returncode, 0)
        self.assertIn("invalid signature", strict_check.stderr)


if __name__ == "__main__":
    unittest.main()
