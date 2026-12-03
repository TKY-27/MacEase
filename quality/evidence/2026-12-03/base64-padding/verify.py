import pathlib
import subprocess
import sys
import tempfile

checkout = pathlib.Path(sys.argv[1]).resolve()
swiftc = pathlib.Path(sys.argv[2]).absolute()
directory = pathlib.Path(__file__).resolve().parent
workspace = tempfile.TemporaryDirectory(prefix="macease-base64-padding-")
output = pathlib.Path(workspace.name)
relative = "Packages/MacEaseKit/Sources/Engine/Operations/Any/Base64.swift"
baseline_ref = "93ebbdca18e7bc1be2e66657c4214f6854578e39"
baseline = subprocess.check_output(["git", "show", baseline_ref + ":" + relative], cwd=checkout, text=True)
candidate = (checkout / relative).read_text()

def body(source, name):
    chunk = source.split("    private static let chunkSize", 1)[1].split("\n", 1)[0]
    functions = source.split("    private static func encode(", 1)[1]
    functions = "    static func encode(" + functions
    functions = functions.replace("    private static func decode(", "    static func decode(")
    return f"enum {name} {{\n    private static let chunkSize{chunk}\n" + functions

support = '''import Foundation
enum InputFailure { case malformed(String) }
enum EngineError: Error { case invalidInput(InputFailure) }
extension String {
    init(localized: String, comment: String) { self = localized }
}
extension FileHandle {
    func readChunk(upToCount count: Int) throws -> Data? { try read(upToCount: count) }
}
'''
(output / "Sources.swift").write_text(support + body(baseline, "BaselineBase64") + body(candidate, "CandidateBase64"))
subprocess.run([str(swiftc), "-O", "-swift-version", "6", "-warnings-as-errors", str(output / "Sources.swift"), str(directory / "Main.swift"), "-o", str(output / "check")], check=True)
subprocess.run([str(output / "check")], check=True)
