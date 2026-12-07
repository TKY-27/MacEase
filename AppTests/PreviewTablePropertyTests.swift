import Testing

@testable import MacEase

struct PreviewTablePropertyTests {
    @Test func copiedGridsRetainEveryCellWhenParsedAsTSV() throws {
        let seed: UInt64 = 6005
        var random = SeededRandom(seed: seed)
        for index in 0..<48 {
            let label: Comment = "seed \(seed) case \(index)"
            let width = Int.random(in: 2...8, using: &random)
            let height = Int.random(in: 1...8, using: &random)
            let cells = ["", "行\n末", "a,b", "quoted\"", "tab\there", "文", "cr\rlf"]
            let rows = (0..<height).map { _ in
                (0..<width).map { _ in cells[Int.random(in: cells.indices, using: &random)] }
            }
            let csv = rows.map { row in
                row.map { "\"" + $0.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }.joined(separator: ",")
            }.joined(separator: "\r\n")
            let table = try PreviewTable.parse(csv, delimiter: .comma)
            let order = Array(rows.indices).shuffled(using: &random)
            let copy = table.copiedText(rows: order)
            #expect(try PreviewTable.parse(copy, delimiter: .tab).rows == order.map { rows[$0] }, label)
        }
    }
}
