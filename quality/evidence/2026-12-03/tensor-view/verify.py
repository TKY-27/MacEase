#!/usr/bin/env python3
import ast
import hashlib
import json
import pathlib
import re
import statistics
import struct
import subprocess
import sys
import tarfile
import tempfile
import time
import tracemalloc

import numpy as np
import onnx


checkout = pathlib.Path(sys.argv[1]).resolve()
assets = pathlib.Path(sys.argv[2]).resolve()
script_path = "scripts/build-ai-audio.sh"
baseline = subprocess.check_output(
    ["git", "show", "93ebbdca18e7bc1be2e66657c4214f6854578e39:" + script_path], cwd=checkout, text=True
)
candidate = (checkout / script_path).read_text()


def inner_tree(script):
    return ast.parse(script.split("r'''", 1)[1].split("'''", 1)[0])


def execute(nodes, scope):
    exec(compile(ast.Module(body=nodes, type_ignores=[]), script_path, "exec"), scope)


def tensor_function(script, scope):
    execute([node for node in inner_tree(script).body if isinstance(node, ast.FunctionDef)], scope)
    return scope["tensor"]


lock = json.loads((checkout / "Vendor/ai-audio.lock").read_text())
for filename, name in [
    ("2stems.tar.gz", "spleeter-original-2stems.tar.gz"),
    ("sherpa-onnx-spleeter-2stems.tar.bz2", "sherpa-onnx-spleeter-2stems.tar.bz2"),
]:
    entry = next(asset for asset in lock["assets"] if asset["name"] == name)
    with (assets / filename).open("rb") as archive:
        assert hashlib.file_digest(archive, "sha256").hexdigest() == entry["sha256"]

with tempfile.TemporaryDirectory(prefix="macease-tensors-") as directory:
    root = pathlib.Path(directory)
    cache = root / "Vendor/src/ai-audio"
    models = root / "Vendor/build/ai-audio/models"
    cache.mkdir(parents=True)
    models.mkdir(parents=True)
    (cache / "spleeter-original-2stems.tar.gz").symlink_to(assets / "2stems.tar.gz")
    with tarfile.open(assets / "sherpa-onnx-spleeter-2stems.tar.bz2") as archive:
        for label in ("vocals", "accompaniment"):
            member = archive.extractfile("sherpa-onnx-spleeter-2stems/" + label + ".onnx")
            assert member is not None
            (models / (label + ".onnx")).write_bytes(member.read())

    scope = dict(np=np, onnx=onnx, re=re, struct=struct, tarfile=tarfile, root=root, runtime=models.parent)
    tensor_function(candidate, scope)
    tree = inner_tree(candidate)
    load_checkpoint = next(
        node for node in tree.body
        if isinstance(node, ast.With) and "spleeter-original-2stems.tar.gz" in ast.unparse(node)
    )
    execute([load_checkpoint], scope)
    weights = scope["weights"]
    records = scope["records"]

    baseline_scope = scope.copy()
    baseline_tensor = tensor_function(baseline, baseline_scope)
    candidate_tensor = tensor_function(candidate, scope)
    comparison = next(
        node for node in tree.body
        if isinstance(node, ast.For) and isinstance(node.target, ast.Tuple)
        and [target.id for target in node.target.elts] == ["label", "offset"]
    )
    for label, namespace in [("baseline", baseline_scope), ("candidate", scope)]:
        namespace["matched"] = {}
        execute([comparison], namespace)
        assert namespace["matched"] == {"vocals": 70, "accompaniment": 70}
        print(label, "actual ONNX parameter checks:", namespace["matched"])

    candidates = []
    for name, value in records.items():
        record = dict(scope["fields"](value))
        if record.get(1) == 1 and record.get(3, 0) == 0:
            candidates.append((record[5], name.decode()))
    size, largest_name = max(candidates)
    old = baseline_tensor(largest_name)
    new = candidate_tensor(largest_name)
    assert old.tobytes() == new.tobytes()
    assert old.shape == new.shape and old.dtype == new.dtype
    assert not old.flags.writeable and not new.flags.writeable
    assert not np.shares_memory(old, np.frombuffer(weights, dtype=np.uint8))
    assert np.shares_memory(new, np.frombuffer(weights, dtype=np.uint8))
    del old, new

    durations = {"baseline": [], "candidate": []}
    peaks = {"baseline": [], "candidate": []}
    for sample in range(9):
        functions = [("baseline", baseline_tensor), ("candidate", candidate_tensor)]
        if sample % 2:
            functions.reverse()
        for label, function in functions:
            tracemalloc.start()
            start = time.perf_counter()
            result = function(largest_name)
            elapsed = time.perf_counter() - start
            peak = tracemalloc.get_traced_memory()[1]
            tracemalloc.stop()
            if sample:
                durations[label].append(elapsed)
                peaks[label].append(peak)
            del result
    print("Largest actual tensor:", largest_name, size, "bytes")
    for label in durations:
        print(label, "median seconds", statistics.median(durations[label]),
              "median traced peak bytes", statistics.median(peaks[label]))


def varint(value):
    result = bytearray()
    while value >= 128:
        result.append((value & 127) | 128)
        value >>= 7
    result.append(value)
    return bytes(result)


def integer_field(number, value):
    return varint(number << 3) + varint(value)


def bytes_field(number, value):
    return varint((number << 3) | 2) + varint(len(value)) + value


def tensor_record(shape, begin, size, dtype=1, shard=0):
    dimensions = b"".join(bytes_field(2, integer_field(1, value)) for value in shape)
    return (integer_field(1, dtype) + bytes_field(2, dimensions) + integer_field(3, shard)
            + integer_field(4, begin) + integer_field(5, size))


fixtures = [
    ("scalar", [1.5], [], 0, 4, 1, 0),
    ("matrix", list(range(6)), [2, 3], 0, 24, 1, 0),
    ("offset", list(range(8)), [2, 3], 4, 24, 1, 0),
    ("bits", [-0.0, float("inf"), float("nan")], [3], 0, 12, 1, 0),
    ("empty", [], [0], 0, 0, 1, 0),
    ("empty-past-end", [1.0], [0], 100, 0, 1, 0),
    ("nondivisible-by-four", [1.0], [1], 0, 3, 1, 0),
    ("incompatible-shape", [1.0, 2.0], [3], 0, 8, 1, 0),
    ("truncated-range", [1.0], [2], 0, 8, 1, 0),
    ("slice-clamps", [1.0], [1], 0, 8, 1, 0),
    ("wrong-type", [1.0], [1], 0, 4, 2, 0),
    ("wrong-shard", [1.0], [1], 0, 4, 1, 1),
]
for name, values, shape, begin, size, dtype, shard in fixtures:
    weights = struct.pack("<" + "f" * len(values), *values)
    record = tensor_record(shape, begin, size, dtype, shard)
    outcomes = []
    for script in (baseline, candidate):
        namespace = dict(np=np, struct=struct, records={b"fixture": record}, weights=weights)
        function = tensor_function(script, namespace)
        try:
            result = function("fixture")
            outcomes.append((result.shape, result.dtype.str, result.tobytes(), result.flags.writeable))
        except (ValueError, AssertionError) as error:
            outcomes.append(type(error))
    assert outcomes[0] == outcomes[1], (name, outcomes)
print("Synthetic semantic comparisons:", len(fixtures))
print("Python:", sys.version.split()[0], "NumPy:", np.__version__, "ONNX:", onnx.__version__)
