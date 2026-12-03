#!/usr/bin/env python3
"""Fails when a Swift comment reaches eight words (AGENTS.md)."""
import pathlib
import re
import sys

LIMIT = 8
DIRECTIVES = ("swift-format", "MARK")
comment = re.compile(r"\s*///?\s?(.*)")
found = False
for root in sys.argv[1:]:
    for path in sorted(pathlib.Path(root).rglob("*.swift")):
        if ".build" in path.parts:
            continue
        for number, line in enumerate(path.read_text().splitlines(), 1):
            match = comment.fullmatch(line)
            if match and not match[1].startswith(DIRECTIVES) and len(match[1].split()) >= LIMIT:
                print(f"{path}:{number}: comment has {LIMIT} or more words")
                found = True
sys.exit(found)
