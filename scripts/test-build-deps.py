#!/usr/bin/env python3
import hashlib
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tarfile
import tempfile
import unittest


SCRIPT = Path(__file__).with_name("build-deps.sh").read_text()


def function(name):
    match = re.search(rf"(?ms)^{name}\(\) \{{\n.*?^\}}", SCRIPT)
    if match is None:
        raise RuntimeError(f"Missing build function: {name}")
    return match.group()


class DependencyUnpackTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="MacEase unpack tests ")
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        for relative in ("Vendor/patches", "cache", "work", "out/licenses"):
            (self.root / relative).mkdir(parents=True)
        self.archive = self.root / "source.tar"
        with tarfile.open(self.archive, "w") as archive:
            for name, content in (("LICENSE", b"fixture license\n"), ("example.txt", b"upstream content\n")):
                entry = tarfile.TarInfo(f"fixture/{name}")
                entry.size = len(content)
                archive.addfile(entry, io.BytesIO(content))
        self.cache = self.root / "cache/fixture-source.tar"
        self.write_lock()
        self.driver = self.root / "build.sh"
        self.driver.write_text(
            'set -euo pipefail\nroot="$1"\nsrc="$root/cache"\nwork="$root/work"\n'
            'out="$root/out"\nlock="$root/Vendor/deps.lock"\n'
            + "\n\n".join(function(name) for name in ("lock_field", "fetch", "unpack", "keep_licenses", "build"))
            + '\nbuild_fixture() { printf "%s\\n" "$1" > "$root/built"; }\nbuild fixture\n'
        )

    def write_lock(self):
        checksum = hashlib.sha256(self.archive.read_bytes()).hexdigest()
        (self.root / "Vendor/deps.lock").write_text(
            f"fixture 1 MIT {checksum} {self.archive.as_uri()} LICENSE\n"
        )

    def patch(self, original="upstream content"):
        (self.root / "Vendor/patches/fixture-required.patch").write_text(
            f"--- a/example.txt\n+++ b/example.txt\n@@ -1 +1 @@\n-{original}\n+patched content\n"
        )

    def build(self):
        return subprocess.run(
            ["/bin/bash", str(self.driver), str(self.root)], capture_output=True, text=True, timeout=10
        )

    def assert_failed(self, result):
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.root / "built").exists())

    def test_unpatched_source_builds(self):
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.root / "built").is_file())
        self.assertEqual((self.root / "work/fixture/example.txt").read_text(), "upstream content\n")
        self.assertEqual((self.root / "out/licenses/fixture/LICENSE").read_text(), "fixture license\n")

    def test_patched_source_reuses_verified_cache(self):
        self.patch()
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / "work/fixture/example.txt").read_text(), "patched content\n")
        cached_stamp = self.cache.stat().st_mtime_ns
        self.archive.unlink()
        (self.root / "built").unlink()
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue((self.root / "built").is_file())
        self.assertEqual((self.root / "work/fixture/example.txt").read_text(), "patched content\n")
        self.assertEqual(self.cache.stat().st_mtime_ns, cached_stamp)

    def test_required_patch_failure_stops_build(self):
        self.patch(original="outdated content")
        self.assert_failed(self.build())
        self.assertEqual((self.root / "work/fixture/example.txt").read_text(), "upstream content\n")

    def test_corrupt_archive_stops_after_partial_extraction(self):
        with tarfile.open(self.archive) as archive:
            header = archive.getmember("fixture/example.txt").offset
        contents = bytearray(self.archive.read_bytes())
        contents[header] ^= 1
        self.archive.write_bytes(contents)
        self.write_lock()
        self.assert_failed(self.build())
        self.assertEqual((self.root / "work/fixture/LICENSE").read_text(), "fixture license\n")

    def test_failed_download_does_not_promote_partial_file(self):
        partial = self.cache.with_suffix(".tar.part")
        partial.write_bytes(self.archive.read_bytes())
        self.archive.unlink()
        self.assert_failed(self.build())
        self.assertTrue(partial.is_file())
        self.assertFalse(self.cache.exists())


class DependencyBuildStampTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="MacEase build stamp tests ")
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        repository = Path(__file__).resolve().parent.parent
        for relative in (
            "scripts/build-hatchzip.sh", "scripts/build-swiftoffice.sh", "Vendor/deps.lock",
            "Native/HatchZip/Cargo.toml", "Native/HatchZip/Cargo.lock", "Native/HatchZip/src/main.rs",
            "Vendor/licenses/swift-corelibs-foundation/LICENSE",
        ):
            destination = self.root / relative
            destination.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(repository / relative, destination)
        for relative in ("Vendor/JSONCompare", "Vendor/patches"):
            shutil.copytree(repository / relative, self.root / relative)
        generator = self.root / "scripts/generate-notices.sh"
        generator.write_text('#!/bin/bash\ncat "$PWD/notice-input" > "$PWD/Vendor/build/THIRD_PARTY_NOTICES.txt"\n')
        generator.chmod(0o755)
        self.notice_input = self.root / "notice-input"
        self.notice_input.write_text("complete notices\n")
        self.driver = self.root / "scripts/build-deps.sh"
        self.driver.write_text(SCRIPT[:SCRIPT.index("\njobs=")] + """
printf 'started\\n' >> "$root/attempts"
mkdir -p "$out/CNative.xcframework"
printf '#!/bin/sh\\n' > "$out/macease-hatchzip"
chmod +x "$out/macease-hatchzip"
cp "$out/macease-hatchzip" "$out/swiftoffice"
mkdir -p "$out/licenses/swiftoffice"
touch "$out/licenses/swiftoffice/LICENSE" "$out/licenses/swiftoffice/THIRD_PARTY_NOTICES.md"
printf 'partial notices\\n' > "$out/THIRD_PARTY_NOTICES.txt"
if [[ "${MACEASE_TEST_BUILD_FAIL:-0}" == 1 ]]; then exit 71; fi
printf 'complete notices\\n' > "$out/THIRD_PARTY_NOTICES.txt"
echo "$stamp" > "$stamp_file"
""")
        commands = self.root / "bin"
        commands.mkdir()
        for name in ("cmake", "meson", "ninja", "pkg-config", "make", "python3", "cargo"):
            command = commands / name
            command.write_text("#!/bin/sh\nexit 0\n")
            command.chmod(0o755)
        self.environment = dict(os.environ, PATH=str(commands) + os.pathsep + os.environ["PATH"])
        self.notices = self.root / "Vendor/build/THIRD_PARTY_NOTICES.txt"

    def build(self, *, force=False, fail=False):
        return subprocess.run(
            ["/bin/bash", str(self.driver), *(["--force"] if force else [])],
            cwd=self.root, env=dict(self.environment, MACEASE_TEST_BUILD_FAIL="1" if fail else "0"),
            capture_output=True, text=True, timeout=10,
        )

    def test_unchanged_cache_skips_rebuild(self):
        for _ in range(2):
            result = self.build()
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / "attempts").read_text().splitlines(), ["started"])
        self.assertEqual(self.notices.read_text(), "complete notices\n")

    def test_cached_build_refreshes_notices_without_recompiling(self):
        self.assertEqual(self.build().returncode, 0)
        self.notice_input.write_text("updated license\n")
        self.assertEqual(self.build().returncode, 0)
        self.assertEqual(self.notices.read_text(), "updated license\n")
        self.assertEqual((self.root / "attempts").read_text().splitlines(), ["started"])

    def test_missing_office_helper_or_licenses_invalidates_cache(self):
        self.assertEqual(self.build().returncode, 0)
        for path in ("swiftoffice", "licenses/swiftoffice/LICENSE", "licenses/swiftoffice/THIRD_PARTY_NOTICES.md"):
            (self.root / "Vendor/build" / path).unlink()
            self.assertEqual(self.build().returncode, 0)
        self.assertEqual((self.root / "attempts").read_text().splitlines(), ["started"] * 4)

    def test_retry_rebuilds_after_partial_failure(self):
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        result = self.build(force=True, fail=True)
        self.assertEqual(result.returncode, 71, result.stdout + result.stderr)
        self.assertEqual(self.notices.read_text(), "partial notices\n")
        result = self.build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / "attempts").read_text().splitlines(), ["started"] * 3)
        self.assertEqual(self.notices.read_text(), "complete notices\n")


class NoticeTests(unittest.TestCase):
    def setUp(self):
        workspace = tempfile.TemporaryDirectory(prefix="MacEase notices ")
        self.addCleanup(workspace.cleanup)
        self.root = Path(workspace.name)
        repo = Path(__file__).resolve().parent.parent
        self.generator = self.root / "scripts/generate-notices.sh"
        self.lock = self.root / "Vendor/deps.lock"
        self.media = self.root / "Vendor/media-tools.lock"
        self.pins = self.root / "Packages/MacEaseKit/Package.resolved"
        header = self.pins.parent / "Sources/TOMLBridge/toml.hpp"
        for path in (self.generator, self.lock, self.media, self.pins, header, self.root / "Vendor/JSONCompare/NOTICE"):
            path.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy(repo / path.relative_to(self.root), path)
        shutil.copytree(repo / "Vendor/licenses", self.root / "Vendor/licenses")
        build = self.root / "Vendor/build"
        for line in self.lock.read_text().splitlines():
            if not line or line.startswith("#"):
                continue
            name, _, _, _, _, licenses = line.split()
            for license_path in licenses.split(","):
                target = build / "licenses" / name / Path(license_path).name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(f"license for {name}\n")
        (build / "hatchzip-third-party.txt").write_text("HatchZip notices\n")
        self.output = build / "THIRD_PARTY_NOTICES.txt"
        self.output.write_text("previous notices\n")

    def generate(self):
        return subprocess.run([self.generator], capture_output=True, text=True, timeout=10)

    def test_pinned_notices_include_linked_and_vendored_code(self):
        result = self.generate()
        self.assertEqual(result.returncode, 0, result.stderr)
        for name in ("license for libdeflate", "swift-cmark", "libyaml", "tomlplusplus", "license for swiftoffice"):
            self.assertIn(name, self.output.read_text())

    def test_unreviewed_native_license_is_rejected(self):
        self.lock.write_text(self.lock.read_text().replace(" MIT ", " GPL-3.0-only ", 1))
        result = self.generate()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("GPL-3.0-only", result.stderr)

    def test_missing_swiftoffice_attribution_keeps_previous_notices(self):
        (self.root / "Vendor/build/licenses/swiftoffice/THIRD_PARTY_NOTICES.md").unlink()
        result = self.generate()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Unicode notices", result.stderr)
        self.assertEqual(self.output.read_text(), "previous notices\n")

    def test_media_license_exceptions_are_package_specific(self):
        pins = self.media.read_text()
        for original, changed in (("gallery-dl ", "other-tool "), ("LGPL-2.1-or-later", "GPL-3.0-only"),
                                  ("ejs-wheel ", "ejs-wheel 9.")):
            with self.subTest(change=changed):
                self.media.write_text(pins.replace(original, changed, 1))
                result = self.generate()
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("notices", result.stderr)
                self.assertEqual(self.output.read_text(), "previous notices\n")

    def test_unlisted_swift_package_is_rejected(self):
        pins = json.loads(self.pins.read_text())
        pins["pins"].append({"identity": "unlisted", "state": {"version": "1.0.0"}})
        self.pins.write_text(json.dumps(pins))
        result = self.generate()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("missing third-party notices", result.stderr)

    def test_missing_license_keeps_previous_notices(self):
        (self.root / "Vendor/licenses/yams/LICENSE").unlink()
        result = self.generate()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("licenses/yams", result.stderr)
        self.assertEqual(self.output.read_text(), "previous notices\n")


if __name__ == "__main__":
    unittest.main()
