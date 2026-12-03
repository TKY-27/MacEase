import Foundation

@main struct Validation {
    static func main() {
        let alphabet = ["A", "\r", "\n", "😀", "e\u{0301}"]
        var level = [""]
        var comparisons = 0
        for length in 0...6 {
            for text in level {
                precondition(baseline(text) == candidate(text), text.debugDescription)
                comparisons += 1
            }
            if length < 6 { level = level.flatMap { prefix in alphabet.map { prefix + $0 } } }
        }
        print("Exhaustive equivalence: \(comparisons) strings, lengths 0...6 over A/CR/LF/emoji/combining sequence")

        let maximumBytes = 4 * 1024 * 1024
        for (name, chunk) in [("ASCII", "a"), ("mixed newlines", "A\r\nB\nC\r"), ("emoji", "😀")] {
            let text = String(repeating: chunk, count: maximumBytes / chunk.utf8.count)
            precondition(baseline(text) == candidate(text))
            func sample(_ scan: (String) -> [Int]) -> Double {
                let start = ContinuousClock.now
                let lines = scan(text)
                precondition(lines.first == 0)
                let elapsed = ContinuousClock.now - start
                return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
            }
            _ = sample(baseline)
            _ = sample(candidate)
            var old: [Double] = [], new: [Double] = []
            for index in 0..<7 {
                if index.isMultiple(of: 2) {
                    old.append(sample(baseline)); new.append(sample(candidate))
                } else {
                    new.append(sample(candidate)); old.append(sample(baseline))
                }
            }
            let before = old.sorted()[3], after = new.sorted()[3]
            print("\(name): UTF8=\(text.utf8.count), old temporary UTF16 buffer=\(text.utf16.count * 2) bytes; before=\(before)s, after=\(after)s, ratio=\(before / after)")
        }
        print("Exact source loops on Linux; no app/UI/macOS timing or RSS claim.")
    }
}
