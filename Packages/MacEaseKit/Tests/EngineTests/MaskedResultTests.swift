import Foundation
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct MaskedResultTests {
    @Test func everyResultWithStagedOutputsKeepsTheMaskedFlag() throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let source = folder.appending(path: "source.png")
        try Data("source".utf8).write(to: source)
        let stamp = try FileStamp(of: source)
        let staged = StagedFile(url: folder.appending(path: "staged.png"), name: "out.png", check: .text(.utf8))
        let results: [ItemResult] = [
            .replace(original: source, output: staged),
            .derived(nextTo: source, outputs: [staged, staged]),
            .groupedDerived(destination: folder, sources: [source: stamp], output: staged),
            .created(in: folder, outputs: [staged, staged]),
            .exported(from: source, stamp: stamp, to: folder, outputs: [staged, staged]),
        ]
        for result in results {
            let outputs: [StagedFile] =
                switch result.hidingSourceContent {
                case .replace(_, let output), .groupedDerived(_, _, let output): [output]
                case .derived(_, let outputs), .created(_, let outputs), .exported(_, _, _, let outputs, _): outputs
                default: []
                }
            #expect(!outputs.isEmpty && outputs.allSatisfy(\.hidesSourceContent), "\(result)")
        }
    }
}
