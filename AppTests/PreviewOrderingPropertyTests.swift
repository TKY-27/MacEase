import Engine
import Foundation
import Testing

@testable import MacEase

struct PreviewOrderingPropertyTests {
    @Test func archiveSortMatchesColumnAndNameOrderOffMain() async throws {
        let seed: UInt64 = 8001
        var random = SeededRandom(seed: seed)
        for index in 0..<40 {
            let label: Comment = "seed \(seed) case \(index)"
            let entries = (0..<Int.random(in: 4...50, using: &random)).map { ordinal in
                ArchiveEntry(
                    id: ordinal, path: "note\(ordinal).txt", isDirectory: ordinal.isMultiple(of: 7),
                    size: ordinal.isMultiple(of: 3) ? nil : Int64.random(in: 0...4, using: &random), isEncrypted: false,
                    modified: nil)
            }.shuffled(using: &random)
            let nodes = try ArchiveTree.nodes(entries)
            let ascending = index.isMultiple(of: 2)
            let byName = index.isMultiple(of: 3)
            let sort = PreviewArchiveSort(column: byName ? .name : .size, ascending: ascending, foldersFirst: true)
            let actual = try await Task.detached { try sort.sorted(nodes) }.value
            let expected = entries.sorted { left, right in
                if byName && left.isDirectory != right.isDirectory { return left.isDirectory }
                if !byName {
                    let lhs = left.isDirectory ? nil : left.size
                    let rhs = right.isDirectory ? nil : right.size
                    if let lhs, let rhs, lhs != rhs { return ascending ? lhs < rhs : lhs > rhs }
                    if (lhs == nil) != (rhs == nil) { return lhs != nil }
                }
                return byName && !ascending ? left.id > right.id : left.id < right.id
            }
            #expect(actual.map(\.name) == expected.map(\.path), label)
        }
    }

    @Test func tokenRangesPreserveScalarsAndIdentifyInvisibleMarks() throws {
        let seed: UInt64 = 8002
        var random = SeededRandom(seed: seed)
        let chunks = ["var x=1", "😀", "'", "/*", "\\", "*/", "\n", "<a>", "\u{202E}", "\u{FE0F}", "e\u{301}", "\""]
        for (index, language) in (PreviewLanguage.allCases + PreviewLanguage.allCases).enumerated() {
            let label: Comment = "seed \(seed) case \(index)"
            let text = (0..<Int.random(in: 0...80, using: &random)).map { _ in
                chunks[Int.random(in: chunks.indices, using: &random)]
            }.joined()
            let units = Array(text.utf16)
            let tokens = try PreviewTokenizer.tokens(text, language: language)
            #expect(try PreviewTokenizer.tokens(text, language: language) == tokens, label)
            var lexicalEnd = 0
            for token in tokens {
                let end = NSMaxRange(token.range)
                try #require(token.range.length > 0 && token.range.location >= 0 && end <= units.count, label)
                #expect(!(0xDC00...0xDFFF).contains(units[token.range.location]), label)
                #expect(!(0xD800...0xDBFF).contains(units[end - 1]), label)
                if token.kind == .invisible {
                    let scalar = try #require(token.invisibleScalar, label)
                    #expect(Array(String(scalar).utf16) == Array(units[token.range.location..<end]), label)
                } else {
                    #expect(token.range.location >= lexicalEnd, label)
                    lexicalEnd = end
                }
            }
        }
    }
}
