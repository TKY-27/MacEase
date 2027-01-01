import Foundation
import MenuCatalog
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct ContentSnifferTests {
    @Test func recognizesRealContentAndRejectsImpostors() throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let png = folder.appending(path: "a.png")
        try Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]).write(to: png)
        let fakeVideo = folder.appending(path: "b.mp4")
        try Data("plain text".utf8).write(to: fakeVideo)
        let mkv = folder.appending(path: "c.mkv")
        try Data([0x1A, 0x45, 0xDF, 0xA3, 0x01]).write(to: mkv)
        let pdf = folder.appending(path: "d.pdf")
        try Data("%PDF-1.7\n".utf8).write(to: pdf)

        #expect(try ContentSniffer.matches(png, kind: .image))
        #expect(try !ContentSniffer.matches(fakeVideo, kind: .video))
        #expect(try ContentSniffer.matches(fakeVideo, kind: .text))
        #expect(try ContentSniffer.matches(mkv, kind: .video))
        #expect(try ContentSniffer.matches(pdf, kind: .pdf))
        #expect(try ContentSniffer.matches(folder, kind: .folder))
        #expect(try !ContentSniffer.matches(folder, kind: .any))
    }

    @Test func recognizesV7TarAndRejectsBrokenHeaders() throws {
        let folder = try TestTemporaryFolders.makeFolder()
        var header = [UInt8](repeating: 0, count: 512)
        header.replaceSubrange(0..<6, with: Array("a.txt\0".utf8))
        header.replaceSubrange(100..<108, with: Array("0000644\0".utf8))
        header.replaceSubrange(108..<116, with: Array("0000000\0".utf8))
        header.replaceSubrange(116..<124, with: Array("0000000\0".utf8))
        header.replaceSubrange(124..<136, with: Array("00000000000\0".utf8))
        header.replaceSubrange(136..<148, with: Array("00000000000\0".utf8))
        header.replaceSubrange(148..<156, with: Array("005415\0 ".utf8))
        let archive = folder.appending(path: "old.tar")
        try Data(header + [UInt8](repeating: 0, count: 1024)).write(to: archive)
        #expect(try ContentSniffer.matches(archive, kind: .archive))

        header[100] = UInt8(ascii: "1")
        try Data(header).write(to: archive)
        #expect(try !ContentSniffer.matches(archive, kind: .archive))
    }
}

@Suite(TestTemporaryFolders()) struct ChecksumTests {
    @Test func hashesFilesAndSkipsPackages() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let file = folder.appending(path: "hello.txt")
        try Data("hello".utf8).write(to: file)
        let package = folder.appending(path: "Tool.app", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 2)
        let options = try #require(OperationPlanner.options(for: .anyChecksum, preset: "sha256", settings: Settings()))
        let batch = OperationPlanner.batch(
            for: OperationRequest(op: .anyChecksum, options: options, inputs: [file, package, file]),
            settings: Settings()
        )

        let outcome = await engine.run(batch, settings: Settings()) { _ in }

        #expect(batch.items.count == 2)
        #expect(outcome.outcomes.last == .skipped(.isDirectory))
        #expect(outcome.clipboardText == "2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824  hello.txt")
        #expect(OperationPlanner.options(for: .anyChecksum, preset: "unknown", settings: Settings()) == nil)
    }
}

@Suite(TestTemporaryFolders()) struct Base64Tests {
    private func run(
        _ operation: Base64Operation, input: URL, outputMode: Settings.OutputMode = .newFile
    ) async throws -> BatchOutcome {
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 2)
        var settings = Settings()
        settings.outputMode = outputMode
        let options = try #require(
            OperationPlanner.options(for: .anyBase64, preset: operation.rawValue, settings: settings))
        let batch = OperationPlanner.batch(
            for: OperationRequest(op: .anyBase64, options: options, inputs: [input]), settings: settings)
        return await engine.run(batch, settings: settings) { _ in }
    }

    @Test func generatedBase64PreservesBytesAndRejectsMisplacedPadding() async throws {
        let seed: UInt64 = 6004
        var random = SeededRandom(seed: seed)
        for index in 0..<18 {
            let label: Comment = "seed \(seed) case \(index)"
            let folder = try TestTemporaryFolders.makeFolder()
            let source = folder.appending(path: "payload.b64")
            let count = index == 0 ? 3 * (1 << 18) : Int.random(in: 1...3000, using: &random)
            let bytes = Data((0..<count).map { _ in UInt8(truncatingIfNeeded: random.next()) })
            var encoded = bytes.base64EncodedData()
            let split = index == 0 ? encoded.count : Int.random(in: 0...encoded.count, using: &random)
            encoded.insert(contentsOf: [9, 10, 13, 32], at: split)
            try encoded.write(to: source)
            let good = try await run(.decode, input: source)
            let output = folder.appending(path: "payload")
            #expect(good.outcomes == [.succeeded(outputs: [output], warnings: [])], label)
            #expect(try Data(contentsOf: output) == bytes, label)
            try FileManager.default.removeItem(at: output)
            encoded.insert(contentsOf: Data("=a===".utf8), at: split)
            try encoded.write(to: source)
            let bad = try await run(.decode, input: source)
            #expect(bad.outcomes == [.failed(.invalidInput(.malformed("This file is not valid Base64.")))], label)
            #expect(try Data(contentsOf: source) == encoded, label)
            #expect(!FileManager.default.fileExists(atPath: output.path), label)
        }
    }

    @Test func roundTripsEmptyTinyAndLargeFiles() async throws {
        for size in [0, 1, (1 << 20) + 123] {
            let folder = try TestTemporaryFolders.makeFolder()
            let source = folder.appending(path: "payload-\(size).bin")
            let bytes = Data((0..<size).map { UInt8($0 % 251) })
            try bytes.write(to: source)
            let encoded = folder.appending(path: source.lastPathComponent + ".b64")

            let encodeOutcome = try await run(.encode, input: source)
            #expect(encodeOutcome.outcomes == [.succeeded(outputs: [encoded], warnings: [])])
            #expect(try Data(contentsOf: encoded) == bytes.base64EncodedData())

            try FileManager.default.removeItem(at: source)
            let decodeOutcome = try await run(.decode, input: encoded)
            #expect(decodeOutcome.outcomes == [.succeeded(outputs: [source], warnings: [])])
            #expect(try Data(contentsOf: source) == bytes)
        }
        #expect(OperationPlanner.options(for: .anyBase64, preset: "invalid", settings: Settings()) == nil)
    }

    @Test func decodeIgnoresASCIIWhitespaceAndUsesSourceNames() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let encoded = folder.appending(path: "note.txt.base64")
        try Data("aGVs\nbG8g\td29y\r\nbGQ=".utf8).write(to: encoded)

        let outcome = try await run(.decode, input: encoded)

        let output = folder.appending(path: "note.txt")
        #expect(outcome.outcomes == [.succeeded(outputs: [output], warnings: [])])
        #expect(try Data(contentsOf: output) == Data("hello world".utf8))

        let unlabeled = folder.appending(path: "payload")
        try Data("eA==".utf8).write(to: unlabeled)
        let unlabeledOutcome = try await run(.decode, input: unlabeled)
        let decoded = folder.appending(path: "payload.decoded")
        #expect(unlabeledOutcome.outcomes == [.succeeded(outputs: [decoded], warnings: [])])
        #expect(try Data(contentsOf: decoded) == Data("x".utf8))
    }

    @Test func decodeRejectsInvalidContentAndWritesNothing() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let invalid = folder.appending(path: "invalid.b64")
        try Data("not base64!".utf8).write(to: invalid)

        let outcome = try await run(.decode, input: invalid)

        guard case .failed(.invalidInput(.malformed(let message))) = outcome.outcomes.first else {
            Issue.record("Expected invalid Base64 failure")
            return
        }
        #expect(message == "This file is not valid Base64.")
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "invalid").path))
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "invalid.decoded").path))
    }

    @Test(arguments: [
        (0, "===="), (0, "AA=A"), (0, "AA======"), (0, "A==="), (0, "AA==AAAA"),
        ((1 << 20) - 4, "AA=\nA"), ((1 << 20) - 4, "==\n=="),
    ])
    func decodeRejectsInvalidPadding(prefixBytes: Int, suffix: String) async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let encoded = folder.appending(path: "padding.b64")
        let text = String(repeating: "A", count: prefixBytes) + suffix
        let original = Data(text.utf8)
        try original.write(to: encoded)

        let outcome = try await run(.decode, input: encoded)

        guard case .failed(.invalidInput(.malformed)) = outcome.outcomes.first else {
            Issue.record("Expected invalid padding failure")
            return
        }
        #expect(try Data(contentsOf: encoded) == original)
        #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "padding").path))
    }

    @Test func decodeNeverReplacesItsSource() async throws {
        let folder = try TestTemporaryFolders.makeFolder()
        let encoded = folder.appending(path: "payload.b64")
        let encodedBytes = Data("eA==".utf8)
        try encodedBytes.write(to: encoded)

        let outcome = try await run(.decode, input: encoded, outputMode: .replace)

        #expect(outcome.outcomes == [.succeeded(outputs: [folder.appending(path: "payload")], warnings: [])])
        #expect(try Data(contentsOf: encoded) == encodedBytes)
    }
}

@Suite(TestTemporaryFolders()) struct SettingsTests {
    @Test func outputModeDefaultsAndMigration() throws {
        #expect(Settings().outputMode == .newFile)
        let legacy = Data(#"{"permanentDelete":true,"image":{"jpegQuality":42}}"#.utf8)
        let migrated = try Settings.decode(legacy)
        #expect(migrated.outputMode == .newFile)
        #expect(migrated.permanentDelete)
        #expect(migrated.image.jpegQuality == 42)
        for mode in Settings.OutputMode.allCases {
            var settings = migrated
            settings.outputMode = mode
            #expect(try Settings.decode(JSONEncoder().encode(settings)) == settings)
        }
        #expect(throws: DecodingError.self) {
            try Settings.decode(Data(#"{"outputMode":"unknown"}"#.utf8))
        }
    }

    @Test func unpreservedStreamsChoiceDefaultsToAskForExistingSettings() throws {
        let legacy = try Settings.decode(Data(#"{"outputMode":"replace","permanentDelete":true}"#.utf8))
        #expect(legacy.unpreservedStreams == .ask)
        #expect(legacy.outputMode == .replace)
        for choice in Settings.UnpreservedStreamsChoice.allCases {
            var settings = legacy
            settings.unpreservedStreams = choice
            #expect(try Settings.decode(JSONEncoder().encode(settings)) == settings)
        }
    }

    @Test func storedValuesSurviveKeysAddedLater() throws {
        var settings = Settings()
        settings.image.jpegQuality = 42
        settings.text.jsonIndent = .tab
        var stored = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as? [String: Any] ?? [:]
        var image = stored["image"] as? [String: Any] ?? [:]
        image.removeValue(forKey: "webpQuality")
        stored["image"] = image
        stored.removeValue(forKey: "video")

        let decoded = try Settings.decode(JSONSerialization.data(withJSONObject: stored))

        #expect(decoded.image.jpegQuality == 42)
        #expect(decoded.text.jsonIndent == .tab)
        #expect(decoded.image.webpQuality == ImageSettings().webpQuality)
        #expect(decoded.video == VideoSettings())
    }
}

@Suite(TestTemporaryFolders()) struct PresetLibraryTests {
    @Test func userEditsOverrideBundledPresetsAndReset() throws {
        let support = try TestTemporaryFolders.makeFolder()
        let library = PresetLibrary(supportDirectory: support)
        var discord = try #require(try library.preset(id: "discord"))
        #expect(discord.video?.targetBytes == 19_400_000)
        discord.video?.maxBytes = 10_000_000
        try library.save(discord)
        #expect(try library.preset(id: "discord")?.video?.maxBytes == 10_000_000)
        #expect(try library.presets().count == library.bundled.count)

        try library.reset(id: "discord")
        #expect(try library.preset(id: "discord")?.video?.maxBytes == 20_000_000)
    }

    @Test func presetNamesFollowTheLanguageAndOlderEditsFallBackToEnglish() throws {
        let support = try TestTemporaryFolders.makeFolder()
        let library = PresetLibrary(supportDirectory: support)
        let email = try #require(try library.preset(id: "email")).name
        #expect(["en", "ja", "zh-Hans", "ko", "fr"].map(email.localized) == ["Email", "メール", "邮件", "이메일", "Email"])

        try Data(#"[{"id":"email","name":{"en":"Post","ja":"郵便"}}]"#.utf8)
            .write(to: support.appending(path: PresetLibrary.fileName))
        let edited = try #require(try library.preset(id: "email"))
        #expect(["en", "ja", "zh-Hans", "ko"].map(edited.name.localized) == ["Post", "郵便", "Post", "Post"])
        try library.save(edited)
        #expect(try library.overrides() == [edited])
    }

    @Test func olderEditsToLimitsKeepBundledNamesAndExplicitNamesSurvive() throws {
        let support = try TestTemporaryFolders.makeFolder()
        let library = PresetLibrary(supportDirectory: support)
        let file = support.appending(path: PresetLibrary.fileName)
        try Data(#"[{"id":"email","name":{"en":"Email","ja":"メール"},"image":{"maxBytes":5000000}}]"#.utf8).write(
            to: file)
        let untouched = try Data(contentsOf: file)
        var email = try #require(try library.preset(id: "email"))
        #expect(["zh-Hans", "ko"].map(email.name.localized) == ["邮件", "이메일"])
        #expect(email.image?.maxBytes == 5_000_000)
        #expect(try Data(contentsOf: file) == untouched)

        email.name.ko = "Email"
        try library.save(email)
        #expect(try library.preset(id: "email")?.name.localized(languageCode: "ko") == "Email")
        #expect(try library.preset(id: "email")?.name.localized(languageCode: "zh-Hans") == "邮件")
    }

    @Test func duplicateUserEntriesDoNotCrash() throws {
        let support = try TestTemporaryFolders.makeFolder()
        let library = PresetLibrary(supportDirectory: support)
        var web = try #require(try library.preset(id: "web"))
        web.image?.quality = 60
        let duplicates = try JSONEncoder().encode([web, web])
        try duplicates.write(to: support.appending(path: PresetLibrary.fileName))
        #expect(try library.preset(id: "web")?.image?.quality == 60)
    }

    @Test func instagramAspectRangeParses() throws {
        let library = PresetLibrary(supportDirectory: try TestTemporaryFolders.makeFolder())
        let aspect = try #require(try library.preset(id: "instagram")?.image?.aspect)
        #expect(abs(aspect.min.value - 0.8) < 0.0001)
        #expect(abs(aspect.max.value - 1.91) < 0.0001)
        #expect(aspect.fit == .crop)
    }

    @Test func aspectRatioStoresPreciseLocaleIndependentNumbers() throws {
        let ratio = AspectRatio(width: 1.2345678901234567, height: 0.875)

        let encoded = try JSONEncoder().encode(ratio)

        #expect(String(decoding: encoded, as: UTF8.self) == "\"1.2345678901234567:0.875\"")
        #expect(try JSONDecoder().decode(AspectRatio.self, from: encoded) == ratio)
    }
}

@Suite(TestTemporaryFolders()) struct EditedPresetTests {
    @Test func planningUsesTheSettingsPresets() throws {
        var settings = Settings()
        let index = try #require(settings.platformPresets.firstIndex { $0.id == "discord" })
        settings.platformPresets[index].video?.maxBytes = 1_000_000
        let options = try #require(OperationPlanner.options(for: .videoCompress, preset: "discord", settings: settings))
        guard case .video(.compress(let compression)) = options, case .platform(let preset) = compression.goal else {
            Issue.record("expected a platform goal, got \(options)")
            return
        }
        #expect(preset.video?.maxBytes == 1_000_000)
    }
}
