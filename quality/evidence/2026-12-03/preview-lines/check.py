import pathlib
import subprocess
import sys

checkout = pathlib.Path(sys.argv[1]).resolve()
swiftc = pathlib.Path(sys.argv[2]).absolute()
output = pathlib.Path(__file__).resolve().parent
relative = "App/Sources/Preview/PreviewTextViewer.swift"
baseline = subprocess.check_output(["git", "show", "93ebbdca18e7bc1be2e66657c4214f6854578e39:" + relative], cwd=checkout, text=True)
candidate = (checkout / relative).read_text()

def body(source):
    return "var lineStarts = [0]" + source.split("var lineStarts = [0]", 1)[1].split("let invisible =", 1)[0] + "return lineStarts"

(output / "Sources.swift").write_text(
    "import Foundation\n@inline(never) func baseline(_ text: String) -> [Int] {\n" + body(baseline)
    + "\n}\n@inline(never) func candidate(_ text: String) -> [Int] {\n" + body(candidate) + "\n}\n"
)
subprocess.run([str(swiftc), "-O", "-swift-version", "6", "-warnings-as-errors", str(output / "Sources.swift"), str(output / "Main.swift"), "-o", str(output / "check")], check=True)
subprocess.run([str(output / "check")], check=True)
