import Foundation
import MenuCatalog
import Synchronization
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct HotPathInvariantPropertyTests {
    @Test func shellQuotedResistsInjectionAndRoundTripsRandomAdversarialPaths() throws {
        let root = try TestTemporaryFolders.makeFolder()
        let canary = root.appending(path: "canary.txt")
        let alphabet: [String] = [
            "a", "Z", "0", "_", "-", ".", "/", " ", "'", "\"", "\\",
            "$HOME", "$(touch \(canary.path))", "`touch \(canary.path)`",
            ";", "&", "|", "*", "?", "[a]", "~", "#", "\n", "\t", "日本語", "🎉",
        ]
        var random = SeededRandom(seed: 0x54E1_1001)
        for _ in 0..<50 {
            let count = Int(random.next() % 10) + 1
            var path = "/tmp/"
            for _ in 0..<count {
                path += alphabet[Int(random.next() % UInt64(alphabet.count))]
            }
            let quoted = FinderPaths.shellQuoted(path)
            let shell = Process()
            shell.executableURL = URL(fileURLWithPath: "/bin/sh")
            shell.arguments = ["-c", "printf '%s' \(quoted)"]
            let output = Pipe()
            shell.standardOutput = output
            try shell.run()
            let bytes = output.fileHandleForReading.readDataToEndOfFile()
            shell.waitUntilExit()
            #expect(shell.terminationStatus == 0)
            #expect(String(decoding: bytes, as: UTF8.self) == path)
        }
        #expect(!FileManager.default.fileExists(atPath: canary.path))
    }

    @Test func streamingTextUTF8ValidatorMatchesFoundationAcrossAdversarialBytes() throws {
        let edgeCases: [[UInt8]] = [
            [],
            [0x00, 0x7F],
            [0xC0, 0x80],
            [0xC1, 0xBF],
            [0xC2, 0x80],
            [0xDF, 0xBF],
            [0xE0, 0x9F, 0xBF],
            [0xE0, 0xA0, 0x80],
            [0xED, 0x9F, 0xBF],
            [0xED, 0xA0, 0x80],
            [0xED, 0xBF, 0xBF],
            [0xEE, 0x80, 0x80],
            [0xF0, 0x8F, 0xBF, 0xBF],
            [0xF0, 0x90, 0x80, 0x80],
            [0xF4, 0x8F, 0xBF, 0xBF],
            [0xF4, 0x90, 0x80, 0x80],
            [0xF5, 0x80, 0x80, 0x80],
            [0x80],
            [0xC2],
            [0xE2, 0x82],
            [0xF0, 0x9F, 0x8E],
        ]
        for bytes in edgeCases {
            let data = Data(bytes)
            #expect(try StreamingText.isValidUTF8(data) == (String(data: data, encoding: .utf8) != nil))
        }
        var random = SeededRandom(seed: 0x07F8_7E57)
        for _ in 0..<400 {
            let mode = random.next() % 3
            var bytes: [UInt8] = []
            let length = Int(random.next() % 64)
            if mode == 0 {
                let sample = "Hello, 世界! 🎉 line\r\n"
                let base = Array(sample.utf8)
                for _ in 0..<length { bytes.append(base[Int(random.next() % UInt64(base.count))]) }
                if random.next() & 1 == 0 {
                    bytes = Array(sample.utf8) + Array(repeating: UInt8(ascii: "a"), count: length)
                }
            } else if mode == 1 {
                for _ in 0..<length { bytes.append(UInt8(truncatingIfNeeded: random.next())) }
            } else {
                bytes = Array(repeating: UInt8(ascii: "x"), count: Int(random.next() % 20))
                bytes.append(contentsOf: edgeCases[Int(random.next() % UInt64(edgeCases.count))])
                bytes.append(contentsOf: Array(repeating: UInt8(ascii: "y"), count: Int(random.next() % 20)))
            }
            let data = Data(bytes)
            let expected = String(data: data, encoding: .utf8) != nil
            #expect(try StreamingText.isValidUTF8(data) == expected)
        }
    }

    @Test func streamingTextRawUTF8LineTransformsMatchUTF16Reference() throws {
        let root = try TestTemporaryFolders.makeFolder()
        let fragments = ["alpha", "beta", "gamma", "日本語", "a b", "  spaced  ", "\tindent\t", "", "   "]
        let endings = ["\n", "\r\n", "\r"]
        var random = SeededRandom(seed: 0x11CE_5000)

        for trial in 0..<24 {
            let lineCount = Int(random.next() % 18) + 1
            var raw = ""
            for i in 0..<lineCount {
                let body = fragments[Int(random.next() % UInt64(fragments.count))]
                let hasEnd = i < lineCount - 1 || (random.next() & 1 == 0)
                let end = hasEnd ? endings[Int(random.next() % UInt64(endings.count))] : ""
                raw += body + end
            }
            let utf8Input = root.appending(path: "utf8-\(trial).txt")
            let utf16Input = root.appending(path: "utf16-\(trial).txt")
            try Data(raw.utf8).write(to: utf8Input)
            var utf16Data = Data([0xFF, 0xFE])
            utf16Data.append(try #require(raw.data(using: .utf16LittleEndian)))
            try utf16Data.write(to: utf16Input)

            for op in LineOperation.allCases {
                let utf8Output = root.appending(path: "out-utf8-\(trial)-\(op.rawValue).txt")
                let utf16Output = root.appending(path: "out-utf16-\(trial)-\(op.rawValue).txt")
                _ = try StreamingText.lines(utf8Input, to: utf8Output, operation: op)
                _ = try StreamingText.lines(utf16Input, to: utf16Output, operation: op)
                let actual = try String(contentsOf: utf8Output, encoding: .utf8)
                let refBytes = try Data(contentsOf: utf16Output)
                let expected = try #require(String(data: refBytes.dropFirst(2), encoding: .utf16LittleEndian))
                #expect(actual == expected, "Differential mismatch for \(op) on trial \(trial)")
            }
        }
    }

    @Test func laneGatePreservesBoundedConcurrencyAndCancellationSafety() async {
        final class Counts: Sendable {
            let state = Mutex<(active: Int, peak: Int, completed: Int)>((0, 0, 0))
        }
        for width in [1, 2, 4] {
            let gate = LaneGate(width: width)
            let counts = Counts()
            await withTaskGroup(of: Void.self) { group in
                for index in 0..<40 {
                    group.addTask {
                        let task = Task {
                            try await gate.acquire()
                            counts.state.withLock {
                                $0.active += 1
                                if $0.active > $0.peak { $0.peak = $0.active }
                            }
                            await Task.yield()
                            counts.state.withLock {
                                $0.active -= 1
                                $0.completed += 1
                            }
                            await gate.release()
                        }
                        if index % 5 == 0 { task.cancel() }
                        _ = try? await task.value
                    }
                }
            }
            let summary = counts.state.withLock { $0 }
            #expect(summary.active == 0)
            #expect(summary.peak <= width)
            #expect(summary.completed > 0)
        }
    }

    @Test func requestPathNormalizationIsIdempotentAndRejectsMalformed() throws {
        let pieces = ["", "dir", "sub dir", "日本語", "file.txt", "a..b", ".hidden"]
        var random = SeededRandom(seed: 0x0A74_C0DE)
        for _ in 0..<200 {
            let parts = (0..<Int(random.next() % 7 + 1)).map { _ in
                pieces[Int(random.next() % UInt64(pieces.count))]
            }
            let path = "/" + parts.joined(separator: "/")
            #expect(RequestPath.isValid(path))
            let once = try #require(RequestPath.normalized(path))
            let twice = try #require(RequestPath.normalized(once))
            #expect(once == twice)
            #expect(once == URL(fileURLWithPath: path).standardizedFileURL.path)
        }
        #expect(!RequestPath.isValid(""))
        #expect(!RequestPath.isValid("relative/path"))
        #expect(!RequestPath.isValid("/a/./b"))
        #expect(!RequestPath.isValid("/a/."))
        #expect(!RequestPath.isValid("/a/../b"))
        #expect(!RequestPath.isValid("/bad\0null"))
    }
}
