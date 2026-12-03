#!/usr/bin/env python3
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile


checkout = Path(sys.argv[1]).resolve()
swift = Path(sys.argv[2]).absolute()
workspace = tempfile.TemporaryDirectory(prefix="macease-flac-retention-evidence-")
output = Path(workspace.name)
baseline = "93ebbdca18e7bc1be2e66657c4214f6854578e39"
formats = "Packages/MacEaseKit/Sources/Formats/"


def original(relative):
    return subprocess.check_output(["git", "show", baseline + ":" + relative], cwd=checkout)


def sources(variant):
    def read(relative):
        return original(relative).decode() if variant == "baseline" else (checkout / relative).read_text()

    result = '''import Foundation
#if os(Linux)
extension String {
    init(localized: String, comment: String = "") { self = localized }
}
func autoreleasepool<T>(invoking body: () throws -> T) rethrows -> T { try body() }
#endif
'''
    for relative in (
        "Common/FormatError.swift", "Common/ByteOrder.swift", "Image/DecodedImageBudget.swift",
        "Audio/AudioTags.swift", "Audio/AudioMetadata.swift", "Audio/ID3Tag.swift",
    ):
        result += read(formats + relative) + "\n"
    model = read(formats + "Containers/MediaModel.swift")
    result += model[model.index("public enum SkippedTrackKind:"):model.index("public protocol MediaMuxer {")]
    file_io = read(formats + "Containers/FileIO.swift")
    result += file_io[:file_io.index("/// Random-access reads")]
    flac = read(formats + "Codecs/FLAC.swift")
    result += flac[:flac.index("/// libFLAC frames")].replace("import CFLAC\n", "")
    return result


with tempfile.TemporaryDirectory(prefix="macease-flac-retention-") as directory:
    package = Path(directory)
    source_dir = package / "Sources/Formats"
    test_dir = package / "Tests/FormatsTests"
    resource_dir = test_dir / "Resources"
    source_dir.mkdir(parents=True)
    resource_dir.mkdir(parents=True)
    (package / "Package.swift").write_text('''// swift-tools-version: 6.2
import PackageDescription
let package = Package(name: "FLACRetentionVerification", targets: [
    .target(name: "Formats"),
    .testTarget(name: "FormatsTests", dependencies: ["Formats"], resources: [.copy("Resources")]),
])
''')
    (source_dir / "Sources.swift").write_text(sources("candidate"))
    shutil.copyfile(
        checkout / "Packages/MacEaseKit/Tests/FormatsTests/FLACMetadataRetentionTests.swift",
        test_dir / "FLACMetadataRetentionTests.swift",
    )
    shutil.copyfile(
        checkout / "Packages/MacEaseKit/Tests/FormatsTests/Resources/ffmpeg-flac.flac",
        resource_dir / "ffmpeg-flac.flac",
    )
    (test_dir / "ContainerFixtures.swift").write_text('''import Foundation
import Testing
enum ContainerFixtures {
    static func resource(_ name: String) throws -> URL {
        try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources"))
    }
    static func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory.appending(path: "\\(UUID().uuidString)-\\(name)")
    }
}
''')
    subprocess.run([str(swift), "test", "--package-path", str(package), "-Xswiftc", "-warnings-as-errors"], check=True)

main = '''import Foundation
@main struct Measurement {
    static func main() {
        do {
            let source = URL(fileURLWithPath: CommandLine.arguments[1])
            if CommandLine.arguments[2] == "tags" {
                let tags = try FLACMetadata.tags(in: source)
                print("title=\\(tags.title.debugDescription) artist=\\(tags.artist.debugDescription) album=\\(tags.album.debugDescription) mime=\\(tags.artwork?.mimeType.debugDescription ?? "nil") artwork=\\(tags.artwork?.data.base64EncodedString() ?? "nil")")
            } else {
                let omitted = try FLACMetadata.unpreservedStreams(in: source)
                print("omitted=\\(omitted.map { String(describing: $0) }.sorted())")
            }
        } catch {
            print("error=\\(error)")
            exit(2)
        }
    }
}
'''
(output / "Main.swift").write_text(main)
executables = {}
for variant in ("baseline", "candidate"):
    source = output / (variant + ".swift")
    source.write_text(sources(variant))
    executable = output / variant
    subprocess.run([str(swift.with_name("swiftc")), "-O", "-swift-version", "6", "-warnings-as-errors", str(source), str(output / "Main.swift"), "-o", str(executable)], check=True)
    executables[variant] = executable

base = original("Packages/MacEaseKit/Tests/FormatsTests/Resources/ffmpeg-flac.flac")
assert base[:4] == b"fLaC"
offset = 4
blocks = []
while True:
    flags = base[offset]
    length = int.from_bytes(base[offset + 1:offset + 4], "big")
    blocks.append((flags & 0x7f, base[offset + 4:offset + 4 + length]))
    offset += 4 + length
    if flags & 0x80:
        break
frames = base[offset:]
assert frames
fixtures = output / "fixtures"
fixtures.mkdir(exist_ok=True)


def fixture(name, contents, audio=frames):
    path = fixtures / (name + ".flac")
    with path.open("wb") as destination:
        destination.write(b"fLaC")
        for index, (kind, body) in enumerate(contents):
            destination.write(bytes([kind | (0x80 if index == len(contents) - 1 else 0)]) + len(body).to_bytes(3, "big"))
            destination.write(body)
        destination.write(audio)
    return path


def measure(path, mode, variant):
    log = output / f"{variant}-{path.stem}-{mode}.log"
    child = os.fork()
    if child == 0:
        descriptor = os.open(log, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        os.dup2(descriptor, 1)
        os.dup2(descriptor, 2)
        os.close(descriptor)
        executable = executables[variant]
        os.execv(str(executable), [str(executable), str(path), mode])
    _, status, usage = os.wait4(child, 0)
    rss_kib = usage.ru_maxrss / 1024 if sys.platform == "darwin" else usage.ru_maxrss
    return os.waitstatus_to_exitcode(status), log.read_text(), rss_kib


padding = bytes(4 * 1024 * 1024)
for padding_mib in (0, 16, 64, 128):
    path = fixture(f"padding-{padding_mib}", blocks + [(1, padding)] * (padding_mib // 4))
    subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-f", "null", "-"], check=True)
    for mode in ("tags", "streams"):
        before = measure(path, mode, "baseline")
        after = measure(path, mode, "candidate")
        assert before[:2] == after[:2] and before[0] == 0, (before, after)
        print(f"padding_mib={padding_mib} mode={mode} baseline_rss_kib={before[2]} candidate_rss_kib={after[2]} equal=true", flush=True)

picture = next(body for kind, body in blocks if kind == 6)
cue_sheet = bytearray(480)
for index, value in ((395, 2), (404, 1), (431, 1), (440, 1), (452, 255)):
    cue_sheet[index] = value
cue_sheet[444:452] = (44_100).to_bytes(8, "big")
marked = fixture("omissions", blocks + [(6, picture), (5, bytes(cue_sheet)), (2, b"MCEZtestpayload")])
subprocess.run(["ffmpeg", "-v", "error", "-i", str(marked), "-f", "null", "-"], check=True)
for mode in ("tags", "streams"):
    before = measure(marked, mode, "baseline")
    after = measure(marked, mode, "candidate")
    assert before[:2] == after[:2] and before[0] == 0, (before, after)
    if mode == "streams":
        assert before[1].strip() == 'omitted=["attachment", "chapter", "unknown"]'
    print(f"omission fixture mode={mode} equal=true result={before[1].strip()}", flush=True)

invalid_stream = fixture("invalid-stream-info", [(0, bytes(34))], audio=b"")
truncated = fixtures / "truncated-padding.flac"
truncated.write_bytes(b"fLaC\x81\x00\x00\x10" + bytes(15))
for path in (invalid_stream, truncated):
    for mode in ("tags", "streams"):
        before = measure(path, mode, "baseline")
        after = measure(path, mode, "candidate")
        assert before[:2] == after[:2] and before[0] == 2, (before, after)
        print(f"rejection={path.stem} mode={mode} equal=true result={before[1].strip()}", flush=True)

print("Exact metadata source and added tests passed on this host; native Mac integration remains required.")
