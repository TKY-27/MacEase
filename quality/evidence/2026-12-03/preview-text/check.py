import pathlib
import subprocess
import sys

checkout = pathlib.Path(sys.argv[1]).resolve()
swiftc = pathlib.Path(sys.argv[2]).absolute()
output = pathlib.Path(__file__).resolve().parent
relative = "App/Sources/Preview/PreviewTextSource.swift"
candidate = (checkout / relative).read_text()
baseline = subprocess.check_output(["git", "show", "93ebbdca18e7bc1be2e66657c4214f6854578e39:" + relative], cwd=checkout, text=True)
encoding = (checkout / "Packages/MacEaseKit/Sources/Engine/Operations/Text/TextEncoding.swift").read_text()

def adapt(source):
    return source.replace("import Darwin", "import Glibc").replace("import Engine\n", "").replace("Darwin.read", "Glibc.read").replace("String(localized:", "String(")

support = '''
import Foundation
import Glibc
enum EngineError: Error { case invalidInput(InputFailure), unexpected(String) }
enum InputFailure: Error { case textEncodingUndetected, malformed(String), unmappableCharacter(line: Int) }
public enum TextEncodingTarget: Sendable { case utf8, utf8BOM, utf16, shiftJIS }
public enum SourceTextEncoding: Sendable { case utf8, utf16LittleEndian, utf16BigEndian, cp932, eucJP }
public enum UnmappablePolicy: Sendable { case fail, questionMark, numericReference, custom }
struct PreviewTrust: Sendable {
    static func evaluate(linkURL: URL, resolvedURL: URL, fileDescriptor: Int32, status: stat, trustedFolders: [String]) -> Self { Self() }
}
struct PreviewFileStamp: Sendable { init(fileStatus: stat) {} }
'''
prelude = candidate.split("struct PreviewTextSource:", 1)[0]
def body(source):
    return "struct PreviewTextSource:" + source.split("struct PreviewTextSource:", 1)[1].split("enum PreviewLanguage:", 1)[0]

(output / "Sources.swift").write_text(support + "\n" + encoding + "\n" + adapt(prelude) + "\n" + adapt(body(baseline).replace("PreviewTextSource", "BaselinePreviewTextSource")) + "\n" + adapt(body(candidate)))
subprocess.run([str(swiftc), "-O", "-swift-version", "6", "-warnings-as-errors", str(output / "Sources.swift"), str(output / "Main.swift"), "-o", str(output / "check")], check=True)
subprocess.run([str(output / "check")], check=True)
