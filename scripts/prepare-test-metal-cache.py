#!/usr/bin/env python3
"""Give the test host's Metal usage database room for one suite."""
from pathlib import Path
import os
import subprocess
import tempfile


def idle(*command):
    result = subprocess.run(command, capture_output=True)
    return result.returncode == 1 and not result.stdout and not result.stderr


def prepare(root):
    root = root.resolve(strict=True)
    db = root / "io.github.tky27.MacEase.tests/com.apple.metal/archiveUsage.db"
    if not db.is_dir() or db.resolve() != db:
        return
    data, lock = db / "data.mdb", db / "lock.mdb"
    if set(db.iterdir()) != {data, lock}:
        return
    for item in (data, lock):
        if item.is_symlink() or not item.is_file() or item.stat().st_nlink != 1 or item.stat().st_uid != os.getuid():
            return
    # A full suite adds about 260 KiB.
    if data.stat().st_size < 512 * 1024 or not idle("/usr/bin/pgrep", "-x", "MacEase Tests"):
        return
    if not idle("/usr/sbin/lsof", "-nP", data, lock):
        return
    with tempfile.TemporaryDirectory(dir=db.parent) as scratch:
        db.rename(Path(scratch) / db.name)
    print("Reset the idle MacEase Tests Metal usage cache.")


if __name__ == "__main__":
    cache = Path(subprocess.check_output(["/usr/bin/getconf", "DARWIN_USER_CACHE_DIR"], text=True).strip())
    if cache.is_absolute():
        prepare(cache)
