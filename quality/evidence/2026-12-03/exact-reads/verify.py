#!/usr/bin/env python3
import pathlib
import shutil
import subprocess
import sys
import tempfile

checkout = pathlib.Path(sys.argv[1]).resolve()
swift = sys.argv[2]
mode = sys.argv[3] if len(sys.argv) > 3 else "candidate"
source_path = "Packages/MacEaseKit/Sources/Formats/Containers/FileIO.swift"

with tempfile.TemporaryDirectory(prefix="macease-exact-reads-") as directory:
    package = pathlib.Path(directory)
    sources = package / "Sources/Formats"
    tests = package / "Tests/FormatsTests"
    sources.mkdir(parents=True)
    tests.mkdir(parents=True)
    (package / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "ExactReadVerification", targets: [
    .target(name: "Formats"),
    .testTarget(name: "FormatsTests", dependencies: ["Formats"]),
])
''')
    if mode == "baseline":
        original = subprocess.check_output(
            ["git", "show", "93ebbdca18e7bc1be2e66657c4214f6854578e39:" + source_path], cwd=checkout, text=True
        )
        (sources / "FileIO.swift").write_text(original)
    else:
        shutil.copyfile(checkout / source_path, sources / "FileIO.swift")
    shutil.copyfile(
        checkout / "Packages/MacEaseKit/Sources/Formats/Common/FormatError.swift",
        sources / "FormatError.swift",
    )
    (sources / "LinuxAutoreleasepool.swift").write_text('''
func autoreleasepool<T>(invoking body: () throws -> T) rethrows -> T {
    try body()
}
''')
    shutil.copyfile(
        checkout / "Packages/MacEaseKit/Tests/FormatsTests/RandomAccessFileTests.swift",
        tests / "RandomAccessFileTests.swift",
    )
    (tests / "ContainerFixtures.swift").write_text('''
import Foundation
enum ContainerFixtures {
    static func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\\(UUID().uuidString)-\\(name)")
    }
}
''')
    result = subprocess.run(
        [swift, "test", "--package-path", str(package), "-Xswiftc", "-warnings-as-errors"]
    )
    sys.exit(result.returncode)
