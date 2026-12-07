import CArchive
import Darwin
import Foundation
import Synchronization
import Testing

@testable import Engine
@testable import Formats

extension ArchiveExtractionRoutingTests {
    private func reviewFixture(
        _ variant: String, in root: URL, format: String = "zip", comment: Int = 0, names: [Data] = []
    ) throws -> URL {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appending(path: "bundle.\(format)")
        let script = try #require(
            Bundle.module.url(forResource: "review-archive-fixtures", withExtension: "py", subdirectory: "Resources"))
        let python = Process()
        python.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        python.arguments =
            [script.path, source.path, variant, String(comment)]
            + names.map { name in
                name.map { String(format: "%02x", $0) }.joined()
            }
        try python.run()
        python.waitUntilExit()
        try #require(python.terminationStatus == 0)
        return source
    }

    private func reviewDestination(in root: URL, name: String) throws -> URL {
        let destination = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: false)
        let resolved = try #require(realpath(destination.path, nil))
        defer { free(resolved) }
        return URL(fileURLWithPath: String(cString: resolved), isDirectory: true)
    }

    @Test func collidingArchiveNamesNeverPublishPartialTrees() async throws {
        let seed: UInt64 = 3003
        var random = SeededRandom(seed: seed)
        for index in 0..<12 {
            let label: Comment = "seed \(seed) case \(index)"
            let folder = try TestVolume.makeFolder()
            let capabilities = try folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            let caseSensitive = try #require(capabilities.volumeSupportsCaseSensitiveNames as Bool?, label)
            let stem = "member\(random.next())"
            let endings = [["é", "e\u{301}"], ["A", "a"], ["folder", "folder/leaf"], ["one", "two"]][index % 4]
            let paths =
                (0..<Int.random(in: 1...8, using: &random)).map { "file\($0)" } + endings.map { stem + "/" + $0 }
            let format = (index / 4).isMultiple(of: 2) ? "zip" : "tar"
            let archive = try reviewFixture("generated", in: folder, format: format, names: paths.map { Data($0.utf8) })
            let original = try Data(contentsOf: archive)
            let (outcome, _, _, _) = try await run(archive, in: folder, native: true)
            let collision = index % 4 == 0 || index % 4 == 2 || (index % 4 == 1 && !caseSensitive)
            if collision {
                guard case .failed(.invalidInput(.archiveNameCollision)) = outcome.outcomes.first else {
                    Issue.record("seed \(seed) case \(index): \(outcome.outcomes)")
                    continue
                }
                #expect(outcome.record == nil, label)
                #expect(!FileManager.default.fileExists(atPath: folder.appending(path: "bundle").path), label)
            } else {
                let contents = try tree(output(outcome))
                for (ordinal, path) in paths.enumerated() {
                    #expect(contents[path] == Data(String(ordinal).utf8), label)
                }
            }
            #expect(try Data(contentsOf: archive) == original, label)
        }
    }

    @Test func memberComponentsEitherNormalizeInsideTheRootOrAreRejected() throws {
        let seed: UInt64 = 3002
        var random = SeededRandom(seed: seed)
        for index in 0..<96 {
            let label: Comment = "seed \(seed) case \(index)"
            let components = (0..<Int.random(in: 2...8, using: &random)).map { _ in
                ["a", "é", "か", ".hidden", "..also", ".", ""][Int.random(in: 0..<7, using: &random)]
            }
            let name = "root/" + components.joined(separator: "/")
            let expected = (["root"] + components.filter { !$0.isEmpty && $0 != "." }).joined(separator: "/")
            #expect(try ArchiveExtractor.checked(name) == expected, label)
            let invalid = ["/" + name, name + "/../leaf", name + "\u{0}"][index % 3]
            #expect(throws: ArchiveError.unsafePath(invalid), label) { try ArchiveExtractor.checked(invalid) }
        }
    }

    @Test func generatedMemberNamesMatchListedAndExtractedPaths() throws {
        let seed: UInt64 = 3001
        var random = SeededRandom(seed: seed)
        let root = try TestVolume.makeFolder()
        let western = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.dosLatinUS.rawValue)))
        for index in 0..<24 {
            let label: Comment = "seed \(seed) case \(index)"
            let folder = root.appending(path: "case-\(index)")
            let japanese = index.isMultiple(of: 2)
            let invalid = index.isMultiple(of: 3)
            let collides = index.isMultiple(of: 5)
            let count = Int.random(in: 2...10, using: &random)
            var names: [Data] = []
            var paths: [String] = []
            for position in 0..<count {
                let stem = ["資料", "写真", "春", "本"][Int.random(in: 0..<4, using: &random)]
                let prefix = "set/\(position)-"
                let suffix = Data(".txt".utf8)
                let word = invalid && position == 0 ? Data([0x82]) : try #require(stem.data(using: .shiftJIS), label)
                let bytes = Data(prefix.utf8) + word + suffix
                names.append(bytes)
                paths.append(
                    japanese && !invalid
                        ? prefix + stem + ".txt" : try #require(String(data: bytes, encoding: western), label))
            }
            if collides { names[count - 1] = names[0]; paths[count - 1] = paths[0] }
            let archive = try reviewFixture("generated", in: folder, names: names)
            let original = try Data(contentsOf: archive)
            #expect(try ArchiveBrowserZIP.list(archive, prefersJapanese: japanese).map(\.path) == paths, label)
            let destination = try reviewDestination(in: folder, name: "extracted")
            do {
                _ = try ArchiveExtractor.extract(
                    archive, into: destination, rawName: "bundle", password: nil, prefersJapanese: japanese
                ) { _ in }
                #expect(!collides, label)
                let result = try tree(destination)
                #expect(Set(result.keys) == Set(paths + ["set/"]), label)
                for (position, path) in paths.enumerated() {
                    #expect(result[path] == Data(String(position).utf8), label)
                }
            } catch ArchiveError.nameCollision {
                #expect(collides, label)
            } catch {
                Issue.record("seed \(seed) case \(index): \(error)")
            }
            #expect(try Data(contentsOf: archive) == original, label)
        }
    }

    @Test(arguments: ["APFS", "Case-sensitive APFS"])
    func collisionsFollowTheActualDestinationVolume(_ filesystem: String) async throws {
        let volume = try TestDiskImage(filesystem: filesystem)
        let caseSensitive = try #require(
            volume.mount.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
                .volumeSupportsCaseSensitiveNames as Bool?)
        #expect(caseSensitive == (filesystem == "Case-sensitive APFS"))
        for format in ["zip", "tar"] {
            for variant in ["duplicate-cp932", "mixed-names", "case", "directory-case", "normalization"] {
                let root = volume.mount.appending(path: UUID().uuidString)
                let source = try reviewFixture(variant, in: root, format: format)
                let original = try Data(contentsOf: source)
                let (outcome, _, _, _) = try await run(source, in: root)
                if caseSensitive && ["case", "directory-case"].contains(variant) {
                    let extracted = try output(outcome)
                    let upper = variant == "case" ? "Readme.txt" : "Folder/first.txt"
                    let lower = variant == "case" ? "readme.txt" : "folder/second.txt"
                    #expect(try Data(contentsOf: extracted.appending(path: upper)) == Data("FIRST".utf8))
                    #expect(try Data(contentsOf: extracted.appending(path: lower)) == Data("SECOND".utf8))
                } else {
                    guard
                        case .failed(.invalidInput(.archiveNameCollision(let first, let second))) = outcome.outcomes
                            .first
                    else {
                        Issue.record(
                            "Expected collision for \(filesystem) / \(format) / \(variant): \(outcome.outcomes)")
                        continue
                    }
                    #expect(first.hasPrefix("1:"))
                    #expect(second.hasPrefix("2:"))
                    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "bundle").path))
                    #expect(outcome.record == nil)
                    #expect(
                        !FileManager.default.fileExists(atPath: root.appending(path: "support/HatchExtractions").path))
                    let registered = try JSONDecoder().decode(
                        [String].self, from: Data(contentsOf: root.appending(path: "support/staging.json")))
                    #expect(registered.isEmpty)
                }
                #expect(try Data(contentsOf: source) == original)
            }
        }
        try volume.close()
    }

    @Test func nativeStreamingBackstopFailsInsteadOfSkippingOrOverwriting() async throws {
        let root = try TestVolume.makeFolder()
        let source = try reviewFixture("duplicate-cp932", in: root, format: "tar")
        let original = try Data(contentsOf: source)
        let (outcome, _, _, _) = try await run(source, in: root, native: true)
        guard case .failed(.invalidInput(.archiveNameCollision(let first, let second))) = outcome.outcomes.first else {
            Issue.record("Native collision was not refused: \(outcome.outcomes)")
            return
        }
        #expect(first.hasPrefix("1:"))
        #expect(second.hasPrefix("2:"))
        #expect(try Data(contentsOf: source) == original)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "bundle").path))
        #expect(outcome.record == nil)
        let registered = try JSONDecoder().decode(
            [String].self, from: Data(contentsOf: root.appending(path: "support/staging.json")))
        #expect(registered.isEmpty)
    }

    @Test(arguments: [false, true])
    func legacyNameInspectionLeavesTheArchiveFolderUnchanged(_ readOnly: Bool) throws {
        let root = try TestVolume.makeFolder()
        let source = try fixture(in: root, variant: "legacy-inspection")
        let original = try Data(contentsOf: source)
        let names = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
        if readOnly { try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path) }
        defer { #expect(chmod(root.path, 0o700) == 0) }
        let descriptor = open(root.path, O_EVTONLY | O_CLOEXEC)
        try #require(descriptor >= 0)
        defer { close(descriptor) }
        let queue = kqueue()
        try #require(queue >= 0)
        defer { close(queue) }
        var subscription = kevent(
            ident: UInt(descriptor), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_ENABLE | EV_CLEAR),
            fflags: UInt32(NOTE_WRITE), data: 0, udata: nil)
        try #require(kevent(queue, &subscription, 1, nil, 0, nil) == 0)
        var checks = 0
        let inspection = try ArchiveNameInspection.inspect(source, prefersJapanese: true) {
            checks += 1
            if checks.isMultiple(of: 256) {
                let observed = try FileManager.default.contentsOfDirectory(atPath: root.path).sorted()
                #expect(observed == names)
            }
        }
        #expect(inspection.needsLegacyDecoder)
        #expect(inspection.inspectionComplete)
        #expect(checks >= 256)
        var event = kevent()
        var timeout = timespec()
        #expect(kevent(queue, nil, 0, &event, 1, &timeout) == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == names)
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func directoryMetadataAfterChildrenIsStillPreserved() async throws {
        let root = try TestVolume.makeFolder()
        let source = try reviewFixture("directory-metadata", in: root, format: "tar")
        let (outcome, _, _, _) = try await run(source, in: root, native: true)
        let extracted = try output(outcome)
        let directory = extracted.appending(path: "folder")
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        let modified = try #require(attributes[.modificationDate] as? Date)
        #expect(modified.timeIntervalSince1970 == 1_234_567_890)
        #expect(try Data(contentsOf: directory.appending(path: "child.txt")) == Data("FIRST".utf8))
    }

    @Test func TARAroundAZIPPayloadKeepsItsOuterFormat() async throws {
        let root = try TestVolume.makeFolder()
        let source = try reviewFixture("nested-zip", in: root, format: "tar")
        try ArchiveListing.verify(source, prefersJapanese: true)
        let (outcome, _, _, _) = try await run(source, in: root, native: true)
        let extracted = try output(outcome)
        let nested = extracted.appending(path: "nested.zip")
        #expect(try ArchiveBrowserZIP.list(nested).map(\.path) == ["file.txt"])
        let payload = root.appending(path: "payload.txt")
        try ArchiveBrowserZIP.extract(nested, ordinal: 0, to: payload, password: nil, limit: 100)
        #expect(try Data(contentsOf: payload) == Data("nested payload".utf8))
    }

    @Test(arguments: Array(65_516...65_535))
    func zip64LocatorUsesTheAbsoluteEndOffset(_ comment: Int) async throws {
        let root = try TestVolume.makeFolder()
        let source = try reviewFixture("zip64-comment", in: root, comment: comment)
        let original = try Data(contentsOf: source)
        #expect(try ArchiveNameInspection.inspect(source, prefersJapanese: true).needsLegacyDecoder)
        try ArchiveListing.verify(source, prefersJapanese: true)
        #expect(try ArchiveBrowserZIP.list(source, prefersJapanese: true).map(\.path) == ["資料.txt"])
        let (outcome, _, _, _) = try await run(source, in: root)
        let extracted = try output(outcome)
        #expect(try Data(contentsOf: extracted.appending(path: "資料.txt")) == Data("FIRST".utf8))
        #expect(try Data(contentsOf: source) == original)
    }

    @Test(arguments: ["symlink", "zip64-symlink"], [16_385, 65_535])
    func longZIPCommentsKeepLinksAndDecodeTheirTargets(variant: String, comment: Int) async throws {
        let root = try TestVolume.makeFolder()
        let source = try reviewFixture(variant, in: root, comment: comment)
        let original = try Data(contentsOf: source)
        let (outcome, _, _, _) = try await run(source, in: root)
        let extracted = try output(outcome)
        let link = extracted.appending(path: "別名")
        var metadata = stat()
        #expect(lstat(link.path, &metadata) == 0)
        #expect(metadata.st_mode & S_IFMT == S_IFLNK)
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == "資料.txt")
        for preference in [false, true] {
            #expect(throws: ZIPBrowserError.unsupportedEntry) {
                try ArchiveBrowserZIP.list(source, prefersJapanese: preference)
            }
        }
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func DOSAttributesDoNotBecomeOversizedPOSIXLinks() async throws {
        let root = try TestVolume.makeFolder()
        let source = try reviewFixture("dos-file", in: root)
        #expect(try ArchiveNameInspection.inspect(source, prefersJapanese: true).unsupportedNativeFeature == nil)
        for preference in [false, true] {
            let entries = try ArchiveBrowserZIP.list(source, prefersJapanese: preference)
            #expect(entries.count == 1)
            let observedSize = try #require(entries.first?.size)
            let expectedSize: Int64 = 70 * 1024
            #expect(observedSize == expectedSize)
        }
        let (outcome, _, _, _) = try await run(source, in: root)
        let extracted = try output(outcome)
        #expect(try Data(contentsOf: extracted.appending(path: "資料.txt")) == Data(repeating: 0, count: 70 * 1024))
    }

    @Test(arguments: ["normal", "my.target", "backup.tar.old"])
    func SFXDetectionIgnoresParentDirectoryNames(_ parent: String) async throws {
        let root = try TestVolume.makeFolder().appending(path: parent)
        let source = try reviewFixture("sfx", in: root)
        #expect(try ArchiveNameInspection.inspect(source, prefersJapanese: true).needsLegacyDecoder)
        let (outcome, _, _, _) = try await run(source, in: root)
        let extracted = try output(outcome)
        #expect(try Data(contentsOf: extracted.appending(path: "資料.txt")) == Data("FIRST".utf8))
    }

    @Test(arguments: ["utf8-flag", "bad-unicode"], [false, true])
    func invalidUTF8DeclarationsFollowOneLegacyRule(_ variant: String, prefersJapanese: Bool) async throws {
        let root = try TestVolume.makeFolder()
        let source = try reviewFixture(variant, in: root)
        let original = try Data(contentsOf: source)
        let expected = prefersJapanese ? "資料.txt" : "Äæù┐.txt"
        let inspected = try ArchiveNameInspection.inspect(source, prefersJapanese: prefersJapanese)
        #expect(inspected.needsLegacyDecoder == prefersJapanese)
        #expect(try ArchiveBrowserZIP.list(source, prefersJapanese: prefersJapanese).map(\.path) == [expected])
        try ArchiveListing.verify(source, prefersJapanese: prefersJapanese)
        let destination = try reviewDestination(in: root, name: "direct")
        let layout = try ArchiveExtractor.extract(
            source, into: destination, rawName: "plain", password: nil, prefersJapanese: prefersJapanese
        ) { _ in }
        #expect(layout == .entries)
        #expect(try Data(contentsOf: destination.appending(path: expected)) == Data("FIRST".utf8))
        #expect(try Data(contentsOf: source) == original)
        let (outcome, _, _, _) = try await run(source, in: root, prefersJapanese: prefersJapanese)
        let extracted = try output(outcome)
        #expect(try Data(contentsOf: extracted.appending(path: expected)) == Data("FIRST".utf8))
        #expect(FileManager.default.fileExists(atPath: source.path) == prefersJapanese)
    }

    @Test(arguments: ["zip", "tar"])
    func nativeExtractionAndVerificationResolveSourceSymlinks(_ format: String) throws {
        let root = try TestVolume.makeFolder()
        let source = try reviewFixture("normal", in: root, format: format)
        let linked = root.appending(path: "linked.\(format)")
        try FileManager.default.createSymbolicLink(at: linked, withDestinationURL: source)
        try ArchiveListing.verify(linked, prefersJapanese: true)
        let destination = try reviewDestination(in: root, name: "output")
        let layout = try ArchiveExtractor.extract(
            linked, into: destination, rawName: "plain", password: nil, prefersJapanese: true
        ) { _ in }
        #expect(layout == .entries)
        #expect(try Data(contentsOf: destination.appending(path: "資料.txt")) == Data("FIRST".utf8))
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: linked.path) == source.path)
    }

    @Test func helperLaunchRejectsAReplacementAfterInspection() async throws {
        let root = try TestVolume.makeFolder()
        let source = try fixture(in: root, encoding: "utf8")
        let marker = root.appending(path: "invoked")
        let target = root.appending(path: "output")
        let executable = try protocolExecutable(in: root, output: target, marker: marker)
        let changed = Mutex(false)
        let replacement = Data("replacement must not be consumed".utf8)
        let (outcome, _, _, _) = try await run(source, in: root, executable: executable) { progress in
            if progress.itemPhases.contains(.extractingInPlace) {
                changed.withLock { state in
                    guard !state else { return }
                    do { try replacement.write(to: source); state = true } catch { Issue.record(error) }
                }
            }
        }
        #expect(changed.withLock { $0 })
        #expect(outcome.outcomes == [.skipped(.changedSinceScan)])
        #expect(try Data(contentsOf: source) == replacement)
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }

    @Test func locationRefusalPrecedesAnyArchiveRead() async throws {
        let root = try TestVolume.makeFolder().appending(path: "CloudStorage")
        let source = try reviewFixture("normal", in: root)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: source.path)
        defer { chmod(source.path, 0o600) }
        let (outcome, _, _, _) = try await run(source, in: root)
        #expect(outcome.outcomes == [.failed(.unexpected("Cloud and network locations cannot be extracted in place"))])
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: "bundle").path))
    }

    @Test func missingProofDuringCleanupKeepsThePasswordError() async throws {
        let root = try TestVolume.makeFolder()
        let source = try fixture(in: root, encoding: "utf8")
        let script = root.appending(path: "remove-proof.py")
        try """
        #!/usr/bin/python3
        import json, pathlib, sys
        request = json.loads(sys.stdin.readline())
        pathlib.Path(request['directory'] + '.filenames.json').unlink()
        print(json.dumps({'event': 'passwordRequired'}), flush=True)
        """.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o700)
        let original = try Data(contentsOf: source)
        let (outcome, _, _, _) = try await run(source, in: root, executable: script)
        #expect(outcome.outcomes == [.failed(.invalidInput(.passwordRequired))])
        #expect(try Data(contentsOf: source) == original)
    }

    @Test(arguments: ["large-utf8-tar", "large-cp932-tar", "large-cp932-invalid-tar"])
    func TARInspectionLimitsKeepTheCompatibleRoute(_ variant: String) async throws {
        let root = try TestVolume.makeFolder()
        let source = try reviewFixture(variant, in: root, format: "tar.gz")
        let original = try Data(contentsOf: source)
        let inspection = try ArchiveNameInspection.inspect(source, prefersJapanese: true)
        #expect(!inspection.inspectionComplete)
        #expect(inspection.needsLegacyDecoder == (variant != "large-utf8-tar"))
        if variant == "large-utf8-tar" {
            let marker = root.appending(path: "invoked")
            let target = root.appending(path: "helper-output", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
            let executable = try protocolExecutable(in: root, output: target, marker: marker)
            let (outcome, _, store, _) = try await run(source, in: root, executable: executable)
            #expect(try output(outcome) == target)
            #expect(outcome.record?.canUndo == false)
            #expect(FileManager.default.fileExists(atPath: marker.path))
            let proof = try #require(
                FileManager.default.contentsOfDirectory(at: store.directory, includingPropertiesForKeys: nil).first {
                    $0.pathExtension == "json"
                })
            let contents = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: proof)) as? [String: Any])
            #expect(contents["inspectionComplete"] as? Bool == false)
            #expect(try Data(contentsOf: source) == original)
            return
        }
        let (outcome, _, _, _) = try await run(source, in: root)
        if variant == "large-cp932-invalid-tar" {
            #expect(outcome.outcomes == [.failed(.invalidInput(.archiveNameEncodingUnsupported))])
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: "bundle").path))
            #expect(outcome.record == nil)
        } else {
            let extracted = try output(outcome)
            #expect(try Data(contentsOf: extracted.appending(path: "資料.txt")) == Data("FIRST".utf8))
            #expect(try Data(contentsOf: extracted.appending(path: "last.txt")) == Data("SECOND".utf8))
            #expect(outcome.record?.canUndo == true)
        }
        #expect(try Data(contentsOf: source) == original)
    }
}
