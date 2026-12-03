import Foundation

@main struct Validation {
    static func main() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "MacEaseBase64-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let source = folder.appending(path: "source")
        let destination = folder.appending(path: "destination")

        func decode(_ encoded: Data, baseline: Bool) throws -> Data {
            try encoded.write(to: source)
            try Data().write(to: destination)
            let writer = try FileHandle(forWritingTo: destination)
            defer { try? writer.close() }
            if baseline {
                try BaselineBase64.decode(source, to: writer, progress: { _ in })
            } else {
                try CandidateBase64.decode(source, to: writer, progress: { _ in })
            }
            return try Data(contentsOf: destination)
        }

        let valid: [(String, [UInt8])] = [
            ("", []), (" \t\n\r\u{000B}\u{000C}", []),
            ("AA==", [0]), ("AAA=", [0, 0]), ("AAAA", [0, 0, 0]),
            ("aGVs\nbG8g\td29y\r\nbGQ=", Array("hello world".utf8)),
            ("AB==", [0]), ("AAB=", [0, 0]),
        ]
        for (text, expected) in valid {
            for baseline in [true, false] {
                let decoded = try decode(Data(text.utf8), baseline: baseline)
                precondition(decoded == Data(expected))
            }
        }
        var rejectedByBaseline = 0
        let invalid = ["====", "AA=A", "AA======", "A===", "AA==AAAA", "AA==\u{00A0}", "?AAA", "AAA"]
        for text in invalid {
            if case .failure = Result(catching: { try decode(Data(text.utf8), baseline: true) }) {
                rejectedByBaseline += 1
            }
            guard case .failure = Result(catching: { try decode(Data(text.utf8), baseline: false) }) else {
                fatalError("invalid input accepted: \(text)")
            }
        }
        precondition(rejectedByBaseline == invalid.count - 3)
        let prefix = String(repeating: "A", count: (1 << 20) - 4)
        for suffix in ["AA=\nA", "==\n=="] {
            let encoded = Data((prefix + suffix).utf8)
            guard case .success = Result(catching: { try decode(encoded, baseline: true) }) else {
                fatalError("baseline boundary defect not reproduced")
            }
            guard case .failure = Result(catching: { try decode(encoded, baseline: false) }) else {
                fatalError("boundary padding accepted")
            }
        }
        for count in [0, 1, 2, 3, (1 << 20) - 1, 1 << 20, (1 << 20) + 1, (1 << 20) + 123] {
            let bytes = Data((0..<count).map { UInt8($0 % 251) })
            let decoded = try decode(bytes.base64EncodedData(), baseline: false)
            precondition(decoded == bytes)
        }
        for suffix in ["AA==", "AAA=", "AAAA"] {
            let encoded = Data((prefix + suffix + String(repeating: "\n", count: 1 << 20)).utf8)
            let old = try decode(encoded, baseline: true)
            let new = try decode(encoded, baseline: false)
            precondition(old == new)
        }
        let large = Data(repeating: 0x51, count: 3 * 1_024 * 1_024).base64EncodedData()
        var before: [Double] = [], after: [Double] = []
        for trial in 0..<6 {
            for baseline in trial.isMultiple(of: 2) ? [true, false] : [false, true] {
                let start = ContinuousClock.now
                let decoded = try decode(large, baseline: baseline)
                let seconds = (ContinuousClock.now - start) / .seconds(1)
                precondition(decoded.count == 3 * 1_024 * 1_024)
                if trial > 0 {
                    if baseline { before.append(seconds) } else { after.append(seconds) }
                }
            }
        }
        print("Valid fixtures: 8; invalid fixtures: 8; split padding regressions: 2; byte roundtrips: 8; trailing-whitespace controls: 3")
        print("Baseline accepted 3 malformed short fixtures and both split-padding fixtures; candidate rejects all.")
        print("4 MiB canonical Base64, median of 5 warmed alternating decode samples: \(before.sorted()[2])s -> \(after.sorted()[2])s")
        print("Actual encode/decode bodies on Linux Foundation; FileHandle autoreleasepool adapted. No Darwin/commit integration execution.")
    }
}
