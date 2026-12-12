#!/usr/bin/env python3
"""Device acceptance requires both suites without skips."""
import json
from pathlib import Path
import sys
import xml.etree.ElementTree as ET

root = Path(sys.argv[1])
cases = [case for report in root.glob("package*.xml") for case in ET.parse(report).iter("testcase")]
if not cases:
    sys.exit("error: no package test results")
skips = [case.attrib["name"] for case in cases if case.find("skipped") is not None]
if skips:
    sys.exit("error: skipped package tests: " + ", ".join(skips))

app = json.loads((root / "app.json").read_text())
if app["passedTests"] == 0 or app["skippedTests"] != 0:
    sys.exit(f"error: app tests passed: {app['passedTests']}, skipped: {app['skippedTests']}")
