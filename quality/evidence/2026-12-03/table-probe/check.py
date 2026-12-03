import pathlib
import subprocess
import sys

checkout = pathlib.Path(sys.argv[1]).resolve()
swiftc = pathlib.Path(sys.argv[2]).absolute()
output = pathlib.Path(__file__).resolve().parent
relative = "App/Sources/Preview/PreviewTable.swift"
baseline = subprocess.check_output(["git", "show", "93ebbdca18e7bc1be2e66657c4214f6854578e39:" + relative], cwd=checkout, text=True)
candidate = (checkout / relative).read_text()

def parser(source):
    return source.split("    // One line, grapheme-safe; controls stay visible.")[0] + "}\n"

(output / "Sources.swift").write_text(parser(baseline).replace("PreviewTable", "BaselineTable") + parser(candidate))
subprocess.run([str(swiftc), "-O", "-swift-version", "6", "-warnings-as-errors", str(output / "Sources.swift"), str(output / "Main.swift"), "-o", str(output / "check")], check=True)
subprocess.run([str(output / "check")], check=True)
