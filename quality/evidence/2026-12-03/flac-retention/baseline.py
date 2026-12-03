import os
from pathlib import Path
import subprocess
import sys


checkout = Path(sys.argv[1]).resolve()
swiftc = Path(sys.argv[2]).absolute()
output = Path(__file__).resolve().parent
formats = "Packages/MacEaseKit/Sources/Formats/"
baseline = "93ebbdca18e7bc1be2e66657c4214f6854578e39"


def original(relative):
    return subprocess.check_output(["git", "show", baseline + ":" + relative], cwd=checkout)


support = '''import Foundation
extension String {
    init(localized: String, comment: String) { self = localized }
}
'''
for relative in (
    "Common/FormatError.swift", "Common/ByteOrder.swift", "Image/DecodedImageBudget.swift",
    "Audio/AudioTags.swift", "Audio/AudioMetadata.swift", "Audio/ID3Tag.swift",
):
    support += original(formats + relative).decode() + "\n"
model = original(formats + "Containers/MediaModel.swift").decode()
support += model[model.index("public enum SkippedTrackKind:"):model.index("public protocol MediaMuxer {")]
flac = original(formats + "Codecs/FLAC.swift").decode()
support += flac[:flac.index("/// libFLAC frames")].replace("import CFLAC\n", "")
(output / "Sources.swift").write_text(support)
(output / "Main.swift").write_text('''import Foundation
@main struct Measurement {
    static func main() throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        if CommandLine.arguments[2] == "tags" {
            let tags = try FLACMetadata.tags(in: source)
            print("title=\\(tags.title ?? "nil") artist=\\(tags.artist ?? "nil") album=\\(tags.album ?? "nil") artwork=\\(tags.artwork?.data.count ?? 0)")
        } else {
            let omitted = try FLACMetadata.unpreservedStreams(in: source)
            print("omitted=\\(omitted)")
        }
    }
}
''')
executable = output / "baseline"
subprocess.run([str(swiftc), "-O", "-swift-version", "6", "-warnings-as-errors", str(output / "Sources.swift"), str(output / "Main.swift"), "-o", str(executable)], check=True)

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
padding_bytes = bytes(4 * 1024 * 1024)
for padding_mib in (0, 16, 64, 128):
    path = fixtures / f"padding-{padding_mib}.flac"
    with path.open("wb") as destination:
        destination.write(b"fLaC")
        for index, (kind, body) in enumerate(blocks):
            last = not padding_mib and index == len(blocks) - 1
            destination.write(bytes([kind | (0x80 if last else 0)]) + len(body).to_bytes(3, "big"))
            destination.write(body)
        for index in range(padding_mib // 4):
            kind = 1 | (0x80 if index == padding_mib // 4 - 1 else 0)
            destination.write(bytes([kind]) + len(padding_bytes).to_bytes(3, "big"))
            destination.write(padding_bytes)
        destination.write(frames)
    subprocess.run(["ffmpeg", "-v", "error", "-i", str(path), "-f", "null", "-"], check=True)
    for mode in ("tags", "streams"):
        log = output / f"baseline-{padding_mib}-{mode}.log"
        child = os.fork()
        if child == 0:
            descriptor = os.open(log, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
            os.dup2(descriptor, 1)
            os.dup2(descriptor, 2)
            os.close(descriptor)
            os.execv(str(executable), [str(executable), str(path), mode])
        _, status, usage = os.wait4(child, 0)
        if os.waitstatus_to_exitcode(status):
            raise RuntimeError(log.read_text())
        print(f"padding_mib={padding_mib} mode={mode} maxrss_kib={usage.ru_maxrss} result={log.read_text().strip()}", flush=True)
