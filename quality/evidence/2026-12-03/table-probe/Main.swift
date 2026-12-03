import Foundation

@main struct Benchmark {
    static func main() throws {
        let alphabet = ["a", ",", ";", "\t", "\r", "\n", "\"", "é"]
        var level = [""]
        var comparisons = 0
        for length in 0...5 {
            for text in level {
                let original = BaselineTable.Format.commaSeparated.layout(of: text)
                let current = PreviewTable.Format.commaSeparated.layout(of: text)
                precondition(original.delimiter.rawValue == current.delimiter.rawValue && original.body == current.body, text.debugDescription)
                for (oldDelimiter, newDelimiter) in [(BaselineTable.Delimiter.comma, PreviewTable.Delimiter.comma), (.semicolon, .semicolon), (.tab, .tab)] {
                    let old = try BaselineTable.parse(text, delimiter: oldDelimiter, maximumDataRows: 2, maximumColumns: 2)
                    let new = try PreviewTable.parse(text, delimiter: newDelimiter, maximumDataRows: 2, maximumColumns: 2)
                    precondition(old.rows == new.rows && old.columnCount == new.columnCount && old.rowsClipped == new.rowsClipped && old.columnsClipped == new.columnsClipped && old.numericColumns == new.numericColumns, text.debugDescription)
                }
                comparisons += 1
            }
            if length < 5 { level = level.flatMap { prefix in alphabet.map { prefix + $0 } } }
        }
        print("Exhaustive equivalence:", comparisons, "strings; every CSV layout and three bounded delimiter parses")
        for text in ["sep=;\r\na;b", "sep=,\ra;b", "sep=\t\na\tb", "sep=;x\na,b", "\"multi\nline;x\";y\n1,2,3", "a,b;c", "a;b\tc"] {
            let original = BaselineTable.Format.commaSeparated.layout(of: text)
            let current = PreviewTable.Format.commaSeparated.layout(of: text)
            precondition(original.delimiter.rawValue == current.delimiter.rawValue && original.body == current.body)
        }
        for (name, text) in [
            ("quoted", "\"" + String(repeating: "a", count: 4 * 1024 * 1024 - 5) + "\";b"),
            ("escaped", "\"" + String(repeating: "a\"\"b", count: 1024 * 1024 - 2) + "\";b"),
            ("plain", String(repeating: "a", count: 4 * 1024 * 1024 - 4) + ";b")
        ] {
            precondition(BaselineTable.Format.commaSeparated.layout(of: text).delimiter.rawValue == PreviewTable.Format.commaSeparated.layout(of: text).delimiter.rawValue)
            func sample(_ baseline: Bool) -> Double {
                let start = ContinuousClock.now
                let delimiter = baseline ? BaselineTable.Format.commaSeparated.layout(of: text).delimiter.rawValue : PreviewTable.Format.commaSeparated.layout(of: text).delimiter.rawValue
                precondition(delimiter == 59)
                let elapsed = ContinuousClock.now - start
                return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            }
            _ = sample(true); _ = sample(false)
            var old: [Double] = [], new: [Double] = []
            for round in 0..<7 {
                if round.isMultiple(of: 2) { old.append(sample(true)); new.append(sample(false)) }
                else { new.append(sample(false)); old.append(sample(true)) }
            }
            print(name, "old", old.sorted()[3], "new", new.sorted()[3], "ratio", old.sorted()[3] / new.sorted()[3])
        }
    }
}
