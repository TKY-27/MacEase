#!/usr/bin/env python3
from contextlib import redirect_stdout
from pathlib import Path
import runpy
import tempfile
import unittest
from unittest.mock import patch


prepare = runpy.run_path(str(Path(__file__).with_name("prepare-test-metal-cache.py")))["prepare"]


class TestMetalCache(unittest.TestCase):
    def test_only_large_idle_test_metadata_is_reset(self):
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch).resolve()
            db = root / "io.github.tky27.MacEase.tests/com.apple.metal/archiveUsage.db"
            db.mkdir(parents=True)
            data, lock = db / "data.mdb", db / "lock.mdb"
            data.touch()
            lock.touch()
            shader = db.parent / "functions.data"
            shader.write_bytes(b"keep")
            prepare(root)
            self.assertTrue(data.exists())
            data.write_bytes(bytes(512 * 1024))
            with patch.dict(prepare.__globals__, idle=lambda *args: False):
                prepare(root)
                self.assertTrue(data.exists())
            idle = prepare.__globals__["idle"]

            def host_stopped(command, *args):
                return command == "/usr/bin/pgrep" or idle(command, *args)

            with patch.dict(prepare.__globals__, idle=host_stopped):
                with lock.open():
                    prepare(root)
                    self.assertTrue(data.exists())
                unknown = db / "extra"
                unknown.touch()
                prepare(root)
                self.assertTrue(unknown.exists())
                unknown.unlink()
                original = root / "original"
                db.rename(original)
                db.symlink_to(original, target_is_directory=True)
                prepare(root)
                self.assertTrue(lock.exists())
                db.unlink()
                original.rename(db)
                with redirect_stdout(None):
                    prepare(root)
                self.assertFalse(db.exists())
            self.assertEqual(shader.read_bytes(), b"keep")


if __name__ == "__main__":
    unittest.main()
