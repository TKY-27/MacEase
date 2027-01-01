#!/usr/bin/env python3
"""Trim, shard, and run prebuilt MacEaseKit SwiftPM tests with exact coverage checks."""

from __future__ import annotations

import argparse
from collections import defaultdict, deque
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import threading
import time
import xml.etree.ElementTree as ET


REGEX_META = re.compile(r"([.^$*+?()\[\]{}|\\])")
ANSI_ESCAPE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
SWIFT_TESTING_SUMMARY = re.compile(r"Test run with (\d+) tests?\b")
XCTEST_ALL_SUMMARY = re.compile(
    r"Test Suite 'All tests' (?:passed|failed) at [^\n]*\n\s*Executed (\d+) tests?,"
)

# Measured CI suite weights (seconds) for balanced LPT bin packing.
SUITE_WEIGHTS: dict[str, float] = {
    "AnimatedImageStreamingTests": 220.0,
    "GIFEncoderTests": 127.0,
    "VideoSpeedTests": 95.0,
    "DownloadConversionTests": 91.0,
    "MediaDownloadPolicyTests": 90.0,
    "MP3OutputTests": 85.0,
    "MenuMigrationFidelityTests": 62.0,
    "ArchiveExtractionRoutingTests": 62.0,
    "VideoAnimationTests": 43.0,
    "StagedMediaFallbackEndToEndTests": 42.0,
    "TOMLConversionMemoryTests": 41.0,
    "ArchiveContentsTests": 37.0,
    "RedactionPropertyTests": 31.0,
    "VideoEditorEfficiencyTests": 30.0,
    "VideoBackgroundMusicTests": 29.0,
    "ImageGainMapIntegrationTests": 27.0,
    "VideoAudioTests": 25.0,
    "VideoCompressionTests": 24.0,
    "MediaToolProcessTests": 23.0,
    "MoveDiskImageTests": 20.0,
    "JSONSortTests": 20.0,
    "PNGQuantizerTests": 18.0,
}

# Real-time download watchdogs run on separate shards.
SPLIT_SUITES = {"EngineTests.MediaDownloadTests"}
TEST_WEIGHTS: dict[str, float] = {
    "EngineTests.MediaDownloadTests/stoppedDownloadStageTimesOut": 274.0,
    "EngineTests.MediaDownloadTests/healthyDownloadStagesFinish": 163.0,
}


def escape_regex(literal: str) -> str:
    return REGEX_META.sub(r"\\\1", literal)


def declared_test_targets(package_dir: Path) -> list[str]:
    manifest = (package_dir / "Package.swift").read_text(encoding="utf-8")
    targets = re.findall(r'\.testTarget\(\s*name:\s*"([^"]+)"', manifest)
    if not targets:
        raise RuntimeError(f"No .testTarget declarations found in {package_dir / 'Package.swift'}")
    return targets


def parse_listed_tests(output: str, targets: list[str]) -> list[str]:
    prefixes = tuple(prefix for target in targets for prefix in (f"{target}.", f"{target}/"))
    seen: set[str] = set()
    discovered: list[str] = []
    for raw_line in output.splitlines():
        line = raw_line.strip()
        if not line.startswith(prefixes):
            continue
        if line not in seen:
            seen.add(line)
            discovered.append(line)
    by_target = {target: 0 for target in targets}
    for test_id in discovered:
        for target in targets:
            if test_id.startswith((f"{target}.", f"{target}/")):
                by_target[target] += 1
                break
    missing = [target for target, count in by_target.items() if count == 0]
    if missing:
        raise RuntimeError(f"Discovered zero tests for target(s): {', '.join(missing)}")
    return discovered


def test_weight(test_id: str) -> float:
    for prefix, weight in TEST_WEIGHTS.items():
        if test_id == prefix or test_id.startswith(f"{prefix}("):
            return weight
    return 1.0


def build_units(tests: list[str]) -> list[tuple[str, float, str, list[str]]]:
    grouped: dict[str, list[str]] = defaultdict(list)
    singles: list[str] = []
    for test_id in tests:
        if "/" in test_id:
            suite_id = test_id.split("/", 1)[0]
            if "." in suite_id and suite_id not in SPLIT_SUITES:
                grouped[suite_id].append(test_id)
                continue
        singles.append(test_id)

    units: list[tuple[str, float, str, list[str]]] = []
    for suite_id, members in grouped.items():
        short_suite = suite_id.rsplit(".", 1)[-1]
        weight = SUITE_WEIGHTS.get(short_suite, max(1.0, 0.4 * len(members)))
        pattern = f"{escape_regex(suite_id)}/"
        units.append((suite_id, weight, pattern, sorted(members)))
    for test_id in singles:
        pattern = f"{escape_regex(test_id)}(/|$)"
        units.append((test_id, test_weight(test_id), pattern, [test_id]))
    return units


def plan_shards(tests: list[str], shard_count: int) -> dict[str, object]:
    if shard_count < 1:
        raise RuntimeError("Shard count must be at least 1")
    units = build_units(tests)
    units.sort(key=lambda item: (-item[1], item[0]))

    loads = [0.0] * shard_count
    shard_patterns: list[list[str]] = [[] for _ in range(shard_count)]
    shard_tests: list[list[str]] = [[] for _ in range(shard_count)]
    for _, weight, pattern, members in units:
        index = min(range(shard_count), key=lambda i: (loads[i], len(shard_tests[i]), i))
        loads[index] += weight
        shard_patterns[index].append(pattern)
        shard_tests[index].extend(members)

    all_expected = set(tests)
    covered: list[str] = []
    shards_data: list[dict[str, object]] = []
    for index in range(shard_count):
        expected = sorted(shard_tests[index])
        if not expected:
            raise RuntimeError(f"Shard {index + 1} received zero tests")
        filter_regex = "^(" + "|".join(shard_patterns[index]) + ")"
        compiled = re.compile(filter_regex)
        matched_bare = {test_id for test_id in tests if compiled.search(test_id)}
        matched_located = {
            test_id for test_id in tests if compiled.search(f"{test_id}/File.swift:1:1")
        }
        expected_set = set(expected)
        if matched_bare != expected_set or matched_located != expected_set:
            raise RuntimeError(
                f"Shard {index + 1} regex mismatch: expected {len(expected_set)}, "
                f"bare {len(matched_bare)}, located {len(matched_located)}"
            )
        covered.extend(expected)
        shards_data.append(
            {
                "shard": index + 1,
                "estimated_seconds": round(loads[index], 1),
                "test_count": len(expected),
                "filter": filter_regex,
                "expected_tests": expected,
            }
        )
    if len(covered) != len(tests) or set(covered) != all_expected:
        raise RuntimeError("Shard plan failed exact disjoint coverage check")
    return {
        "total_tests": len(tests),
        "shard_count": shard_count,
        "shards": shards_data,
    }


def command_trim(args: argparse.Namespace) -> None:
    build_dir = args.package.resolve() / ".build"
    if not build_dir.is_dir():
        raise RuntimeError(f"Missing SwiftPM build directory: {build_dir}")

    # Remove compiler-only caches and unlinked static objects; keep test bundles and metadata.
    removable_dirs = (
        build_dir / "out/Intermediates.noindex",
        build_dir / "out/SDKExplicitPrecompiledModules",
        build_dir / "out/ModuleCache.noindex",
        build_dir / "out/SDKStatCaches.noindex",
        build_dir / "out/CompilationCache.noindex",
        build_dir / "arm64-apple-macosx/debug/ModuleCache",
    )
    for directory in removable_dirs:
        if directory.is_dir() and not directory.is_symlink():
            shutil.rmtree(directory)

    native_debug = build_dir / "arm64-apple-macosx/debug"
    if native_debug.is_dir():
        for entry in native_debug.glob("*.build"):
            if entry.is_dir() and not entry.is_symlink():
                shutil.rmtree(entry)
        benchmarks = native_debug / "Benchmarks"
        if benchmarks.is_file():
            benchmarks.unlink()

    swiftbuild_products = build_dir / "out/Products/Debug"
    if swiftbuild_products.is_dir():
        for pattern in ("Benchmarks", "*.o", "*.a"):
            for entry in swiftbuild_products.glob(pattern):
                if entry.is_file() and not entry.is_symlink():
                    entry.unlink()


def command_plan(args: argparse.Namespace) -> None:
    package_dir = args.package.resolve()
    targets = declared_test_targets(package_dir)
    result = subprocess.run(
        [
            "swift",
            "test",
            "--package-path",
            str(package_dir),
            "--force-resolved-versions",
            "--skip-build",
            "--list-tests",
        ],
        capture_output=True,
        text=True,
        check=False,
    )
    if result.returncode != 0:
        sys.stderr.write(result.stdout)
        sys.stderr.write(result.stderr)
        raise RuntimeError(f"swift test --list-tests failed with status {result.returncode}")

    tests = parse_listed_tests(result.stdout, targets)
    plan = plan_shards(tests, args.shards)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(json.dumps(plan, indent=2) + "\n", encoding="utf-8")
    print(f"Planned {plan['total_tests']} tests across {plan['shard_count']} shards:")
    for entry in plan["shards"]:
        print(
            f"  shard {entry['shard']}: {entry['test_count']} tests, "
            f"est {entry['estimated_seconds']}s"
        )


def parse_reported_test_count(combined_output: str) -> int:
    cleaned = ANSI_ESCAPE.sub("", combined_output)
    swift_testing = sum(int(match) for match in SWIFT_TESTING_SUMMARY.findall(cleaned))
    xctest = sum(int(match) for match in XCTEST_ALL_SUMMARY.findall(cleaned))
    return swift_testing + xctest


def recent_event_lines(events_path: Path, limit: int = 20) -> tuple[list[str], tuple[tuple[str, int, int], ...]]:
    candidates = [p for p in (events_path,) if p.is_file() and p.stat().st_size > 0]
    tmpdir = Path(os.environ.get("TMPDIR", "/tmp"))
    candidates.extend(
        p for p in sorted(tmpdir.glob("swiftpm-test-output-*/event-stream-*.jsonl"))
        if p.is_file() and p.stat().st_size > 0
    )
    candidates.sort(key=lambda p: p.stat().st_mtime, reverse=True)
    signature = tuple(sorted((str(p), p.stat().st_size, p.stat().st_mtime_ns) for p in candidates))
    for stream in candidates:
        formatted: list[str] = []
        try:
            for line in stream.read_text(encoding="utf-8", errors="replace").splitlines()[-limit:]:
                payload = json.loads(line).get("payload", {})
                test_id = payload.get("testID") if isinstance(payload, dict) else None
                if not test_id:
                    continue
                case_info = payload.get("_testCase")
                case_name = case_info.get("displayName") if isinstance(case_info, dict) else None
                formatted.append(f"{payload.get('kind', 'event')}\t{test_id}" + (f"\tcase={case_name}" if case_name else ""))
        except (OSError, json.JSONDecodeError):
            continue
        if formatted:
            return formatted[-limit:], signature
    return [], signature


def find_helper_pids(root_pid: int) -> list[tuple[int, str]]:
    result = subprocess.run(["/bin/ps", "-axo", "pid=,ppid=,pgid=,comm="], capture_output=True, text=True, timeout=5, check=False)
    if result.returncode != 0:
        return []
    children: dict[int, list[int]] = defaultdict(list)
    info: dict[int, tuple[int, str]] = {}
    for line in result.stdout.splitlines():
        parts = line.strip().split(None, 3)
        if len(parts) == 4 and parts[0].isdigit() and parts[1].isdigit() and parts[2].isdigit():
            pid, ppid, pgid = int(parts[0]), int(parts[1]), int(parts[2])
            children[ppid].append(pid)
            info[pid] = (pgid, Path(parts[3]).name)
    descendants: set[int] = set()
    queue: deque[int] = deque([root_pid])
    while queue:
        pid = queue.popleft()
        if pid not in descendants:
            descendants.add(pid)
            queue.extend(children.get(pid, ()))
    descendants.update(pid for pid, (pgid, _) in info.items() if pgid == root_pid)
    helpers = [(pid, info[pid][1]) for pid in sorted(descendants) if pid in info and info[pid][1].startswith(("swiftpm-testing", "xctest"))]
    return helpers or ([(root_pid, info[root_pid][1])] if root_pid in info else [])


def capture_stall_sample(
    label: str, root_pid: int, diagnostics_dir: Path, idle_seconds: float, recent_events: list[str]
) -> None:
    diagnostics_dir.mkdir(parents=True, exist_ok=True)
    note = f"Stall snapshot: {label} (idle={idle_seconds:.0f}s; event-stream may lag if buffered)"
    (diagnostics_dir / f"{label}-events.txt").write_text("\n".join([note, *(recent_events or ["(none)"])]) + "\n", encoding="utf-8")
    print(f"[stall:{label}] idle={idle_seconds:.0f}s latest={recent_events[-1] if recent_events else '(none)'}", flush=True)
    for pid, comm in find_helper_pids(root_pid)[:2]:
        sample_file = diagnostics_dir / f"{label}-sample-{pid}.txt"
        try:
            subprocess.run(["/usr/bin/sample", str(pid), "1", "-mayDie", "-file", str(sample_file)], capture_output=True, text=True, timeout=15, check=False)
            if sample_file.is_file() and sample_file.stat().st_size > 0:
                lines = [
                    line[:180]
                    for line in sample_file.read_text(encoding="utf-8", errors="replace").splitlines()
                    if "Thread_" in line or (line.startswith("      ") and not line.startswith("          "))
                ][:30]
                print(f"[stall:{label}] sample {comm} (pid {pid}) saved ({sample_file.name}):", flush=True)
                for line in lines:
                    print(f"[stall:{label}] {line}", flush=True)
        except (OSError, subprocess.SubprocessError) as error:
            print(f"[stall:{label}] sample pid {pid} error: {error}", flush=True)


def terminate_process_group(pgid: int) -> None:
    try:
        os.killpg(pgid, signal.SIGTERM)
    except (ProcessLookupError, PermissionError):
        return
    for _ in range(20):
        try:
            os.killpg(pgid, 0)
        except (ProcessLookupError, PermissionError):
            return
        threading.Event().wait(0.1)
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass


def command_run(args: argparse.Namespace) -> None:
    plan = json.loads(args.plan.read_text(encoding="utf-8"))
    shard = next((item for item in plan["shards"] if item["shard"] == args.shard), None)
    if shard is None:
        raise RuntimeError(f"Shard {args.shard} not found in {args.plan}")

    expected_count = int(shard["test_count"])
    args.results_dir.mkdir(parents=True, exist_ok=True)
    xunit_path = args.results_dir / "package.xml"
    args.events.parent.mkdir(parents=True, exist_ok=True)

    env = dict(os.environ, MACEASE_MEDIA_TOOLS=str(args.media_tools.resolve()))
    command = [
        "swift",
        "test",
        "--skip-build",
        "--no-parallel",
        "--force-resolved-versions",
        "--package-path",
        str(args.package.resolve()),
        "--filter",
        str(shard["filter"]),
        "--xunit-output",
        str(xunit_path),
        "--event-stream-output-path",
        str(args.events),
    ]
    print(
        f"Running shard {args.shard}/{plan['shard_count']} "
        f"({expected_count} expected tests, est {shard['estimated_seconds']}s)",
        flush=True,
    )

    # Isolate child process group so cancelled or timed-out runs leave no orphan test helpers.
    process = subprocess.Popen(
        command,
        env=env,
        stdin=subprocess.DEVNULL,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
        start_new_session=True,
    )
    stop_heartbeat = threading.Event()
    state_lock = threading.Lock()
    last_activity = [time.monotonic()]
    cleaned_up = [False]

    def cleanup_once() -> None:
        with state_lock:
            if cleaned_up[0]:
                return
            cleaned_up[0] = True
        terminate_process_group(process.pid)

    def handle_signal(signum: int, _frame: object) -> None:
        stop_heartbeat.set()
        cleanup_once()
        raise SystemExit(128 + signum)

    signal.signal(signal.SIGTERM, handle_signal)
    signal.signal(signal.SIGINT, handle_signal)

    def heartbeat() -> None:
        _, last_sig = recent_event_lines(args.events)
        snapshots = 0
        interval = max(1, int(args.heartbeat_seconds))
        while not stop_heartbeat.wait(interval):
            if process.poll() is not None:
                return
            recent, sig = recent_event_lines(args.events)
            now = time.monotonic()
            with state_lock:
                if sig != last_sig:
                    last_sig = sig
                    last_activity[0] = now
                    snapshots = 0
                idle = now - last_activity[0]
            if recent:
                print(f"[heartbeat] idle={idle:.0f}s {recent[-1]}", flush=True)
            if (
                args.diagnostics_dir
                and args.stall_sample_seconds > 0
                and snapshots < 2
                and idle >= args.stall_sample_seconds * (snapshots + 1)
            ):
                snapshots += 1
                capture_stall_sample(f"stall-{snapshots}", process.pid, args.diagnostics_dir, idle, recent)

    watcher = threading.Thread(target=heartbeat, daemon=True)
    watcher.start()

    output_lines: list[str] = []
    try:
        assert process.stdout is not None
        for line in process.stdout:
            sys.stdout.write(line)
            sys.stdout.flush()
            output_lines.append(line)
            with state_lock:
                last_activity[0] = time.monotonic()
        returncode = process.wait()
    finally:
        stop_heartbeat.set()
        cleanup_once()

    if returncode != 0:
        raise SystemExit(returncode)

    reported = parse_reported_test_count("".join(output_lines))
    if reported != expected_count:
        raise RuntimeError(
            f"Shard {args.shard} test count mismatch: expected {expected_count}, reported {reported}"
        )

    reports = sorted(args.results_dir.glob("package*.xml"))
    xml_cases = [case for report in reports for case in ET.parse(report).iter("testcase")]
    if not xml_cases:
        raise RuntimeError(f"Shard {args.shard} produced no xUnit testcase entries in {args.results_dir}")
    print(
        f"Verified shard {args.shard}: {reported}/{expected_count} tests reported "
        f"({len(xml_cases)} xUnit cases across {len(reports)} report(s))."
    )


def main() -> None:
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)

    trim_parser = subparsers.add_parser("trim")
    trim_parser.add_argument("--package", type=Path, required=True)
    trim_parser.set_defaults(func=command_trim)

    plan_parser = subparsers.add_parser("plan")
    plan_parser.add_argument("--package", type=Path, required=True)
    plan_parser.add_argument("--shards", type=int, required=True)
    plan_parser.add_argument("--output", type=Path, required=True)
    plan_parser.set_defaults(func=command_plan)

    run_parser = subparsers.add_parser("run")
    run_parser.add_argument("--package", type=Path, required=True)
    run_parser.add_argument("--plan", type=Path, required=True)
    run_parser.add_argument("--shard", type=int, required=True)
    run_parser.add_argument("--media-tools", type=Path, required=True)
    run_parser.add_argument("--events", type=Path, required=True)
    run_parser.add_argument("--results-dir", type=Path, required=True)
    run_parser.add_argument("--diagnostics-dir", type=Path)
    run_parser.add_argument("--stall-sample-seconds", type=int, default=300)
    run_parser.add_argument("--heartbeat-seconds", type=int, default=120)
    run_parser.set_defaults(func=command_run)

    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        sys.exit(f"error: {error}")
