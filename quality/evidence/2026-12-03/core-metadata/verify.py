import pathlib
import subprocess
import sys
import tempfile

checkout = pathlib.Path(sys.argv[1]).resolve()
swift = pathlib.Path(sys.argv[2]).absolute()
workspace = tempfile.TemporaryDirectory(prefix="macease-core-metadata-")
directory = pathlib.Path(workspace.name)
relative = "Packages/MacEaseKit/Sources/Engine/Operations/Folder/FolderScan.swift"
def grouping(source):
    start = source.index("        let filtered = files.filter {")
    end = source.index("        let total = Double", start)
    return source[start:end] + "        return candidates\n"

baseline = "93ebbdca18e7bc1be2e66657c4214f6854578e39"
body = grouping(subprocess.check_output(["git", "show", baseline + ":" + relative], cwd=checkout, text=True))
after = grouping((checkout / relative).read_text())
assert body != after
header = '''import Foundation

struct SizedFile: Hashable { let url: URL; let bytes: Int64 }
struct FolderSettings {
    var duplicateMinimumBytes: Int64 = 0
    var duplicatesIgnoreEmpty = false
    var duplicatesMatchNames = false
    var duplicatesMatchModificationSecond = false
}
enum EngineError: Error { case decodeFailed(String) }
private struct CandidateKey: Hashable {
    let bytes: Int64
    let name: String?
    let second: Int64?
}
'''
functions = ""
for name, implementation in (("before", body), ("after", after)):
    functions += f"func {name}(_ files: [SizedFile], settings: FolderSettings) throws -> [[SizedFile]] {{\n{implementation}}}\n"
main = r'''
let root = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
let mode = CommandLine.arguments[2]
let count = Int(CommandLine.arguments[3]) ?? 16_000
let files = (0..<count).map { SizedFile(url: root.appending(path: "copy-\($0)"), bytes: Int64($0 % 8)) }
var settings = FolderSettings()
settings.duplicatesMatchModificationSecond = CommandLine.arguments.count > 4
if mode == "before" || mode == "after" {
    let start = ContinuousClock.now
    let groups = try mode == "before" ? before(files, settings: settings) : after(files, settings: settings)
    print("mode=\(mode) files=\(count) groups=\(groups.count) seconds=\((ContinuousClock.now - start) / .seconds(1))")
} else {
    for matchTime in [false, true] {
        settings.duplicatesMatchModificationSecond = matchTime
        var baseline: [Double] = []
        var candidate: [Double] = []
        for trial in 0..<6 {
            let baselineFirst = trial.isMultiple(of: 2)
            var expected: Set<Set<SizedFile>>?
            for useBaseline in baselineFirst ? [true, false] : [false, true] {
                let fresh = files.map { SizedFile(url: URL(fileURLWithPath: $0.url.path), bytes: $0.bytes) }
                let start = ContinuousClock.now
                let groups = try useBaseline ? before(fresh, settings: settings) : after(fresh, settings: settings)
                let seconds = (ContinuousClock.now - start) / .seconds(1)
                let canonical = Set(groups.map(Set.init))
                if let expected {
                    guard canonical == expected else { fatalError("group mismatch") }
                } else {
                    expected = canonical
                }
                if trial > 0 {
                    if useBaseline { baseline.append(seconds) } else { candidate.append(seconds) }
                }
            }
        }
        let old = baseline.sorted()[2]
        let new = candidate.sorted()[2]
        print("match_time=\(matchTime) files=\(count) baseline_seconds=\(old) candidate_seconds=\(new) speedup=\(old / new)")
    }
    let missing = [SizedFile(url: root.appending(path: "missing"), bytes: 1)]
    for matchTime in [false, true] {
        settings.duplicatesMatchModificationSecond = matchTime
        let old = Result { try before(missing, settings: settings) }
        let new = Result { try after(missing, settings: settings) }
        guard case .failure = old else { fatalError("baseline metadata failure missing") }
        if matchTime {
            guard case .failure = new else { fatalError("enabled date error was lost") }
        } else {
            guard case .success(let groups) = new, groups.isEmpty else { fatalError("unnecessary date lookup") }
        }
    }
    print("Missing-path metadata control: enabled date matching still throws; disabled setting performs no date read.")
}
'''
program = directory / "main.swift"
program.write_text(header + functions + main)
executable = directory / "grouping"
subprocess.run([str(swift), "-O", "-warnings-as-errors", str(program), "-o", str(executable)], check=True)
fixtures = directory / "fixtures"
fixtures.mkdir(exist_ok=True)
for index in range(16_000):
    file = fixtures / f"copy-{index}"
    if not file.exists():
        file.write_bytes(bytes(index % 8))
subprocess.run([str(executable), str(fixtures), "compare", "16000"], check=True)
