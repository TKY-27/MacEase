import Foundation

@main struct Validation {
    static func main() throws {
        let unicode = "Hello 日本語 😀 Привет\n"
        var cases: [(Data, Bool)] = [
            (Data(), false), (Data("Hello".utf8), false), (Data(unicode.utf8), false),
            (Data([0xEF, 0xBB, 0xBF]) + Data(unicode.utf8), false),
            (Data([0x93, 0xFA, 0x96, 0x7B]), false),
            (Data([0x41, 0xE3, 0x81]), true), (Data([0x41, 0xE3, 0x81]), false),
            (Data([0x01]), false), (Data([0xFF, 0xFE, 0x41, 0, 0xBC]), true),
            (Data([0xFF, 0xFE, 0x41, 0, 0xBC]), false),
        ]
        for encoding in [String.Encoding.utf16LittleEndian, .utf16BigEndian, .utf32LittleEndian, .utf32BigEndian] {
            if let bytes = unicode.data(using: encoding) { cases.append((bytes, false)) }
        }
        var comparisons = 0
        for (bytes, truncated) in cases {
            let old = BaselinePreviewTextSource(bytes: bytes, truncated: truncated)
            let new = PreviewTextSource(bytes: bytes, truncated: truncated)
            precondition(old.detectedEncoding == new.detectedEncoding)
            for encoding in PreviewEncoding.allCases {
                let original = Result { try old.decoded(as: encoding) }
                let current = Result { try new.decoded(as: encoding) }
                switch (original, current) {
                case (.success(let lhs), .success(let rhs)): precondition(lhs == rhs)
                case (.failure(let lhs), .failure(let rhs)):
                    precondition(String(describing: lhs) == String(describing: rhs))
                default: fatalError("changed behavior for \(encoding), \(Array(bytes)), truncated \(truncated)")
                }
                comparisons += 1
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("changing.txt")
        try Data([0xC3, 0xA9]).write(to: file)
        let old = try BaselinePreviewTextSource.read(file)
        let new = try PreviewTextSource.read(file)
        try Data("replacement".utf8).write(to: file)
        let previousText = try old.decoded(as: .automatic)
        let currentText = try new.decoded(as: .automatic)
        let replacedText = try PreviewTextSource.read(file).decoded(as: .automatic)
        precondition(previousText == currentText && currentText == "é")
        precondition(replacedText == "replacement")
        print("Behavior comparisons: \(comparisons); file snapshot: passed")

        let bytes = Data(repeating: UInt8(ascii: "a"), count: PreviewTextSource.maximumBytes)
        func sample(baseline: Bool) throws -> Double {
            let begin = ContinuousClock.now
            if baseline {
                let source = BaselinePreviewTextSource(bytes: bytes, truncated: false)
                let text = try source.decoded(as: .automatic)
                precondition(text.utf8.count == bytes.count)
                precondition(source.detectedEncoding == .utf8)
            } else {
                let source = PreviewTextSource(bytes: bytes, truncated: false)
                let text = try source.decoded(as: .automatic)
                precondition(text.utf8.count == bytes.count)
                precondition(source.detectedEncoding == .utf8)
            }
            let elapsed = ContinuousClock.now - begin
            return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        }
        _ = try sample(baseline: true)
        _ = try sample(baseline: false)
        var originals: [Double] = [], currents: [Double] = []
        for index in 0..<7 {
            if index.isMultiple(of: 2) {
                originals.append(try sample(baseline: true)); currents.append(try sample(baseline: false))
            } else {
                currents.append(try sample(baseline: false)); originals.append(try sample(baseline: true))
            }
        }
        let before = originals.sorted()[originals.count / 2]
        let after = currents.sorted()[currents.count / 2]
        print("4 MiB ASCII source init + automatic decode, median of 7 warmed alternating samples")
        print("Baseline seconds: \(before), candidate seconds: \(after), ratio: \(before / after)")
        print("Linux exact decoding bodies; filesystem trust metadata adapted. No macOS/UI validation.")
    }
}
