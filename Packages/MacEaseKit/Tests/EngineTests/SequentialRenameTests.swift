import Darwin
import Foundation
import MenuCatalog
import Testing
import os

@testable import Engine

@Suite(TestTemporaryFolders()) struct SequentialRenameTests {
    private func fixture(_ entries: [String: String]) throws -> URL {
        let folder = try TestTemporaryFolders.makeFolder().resolvingSymlinksInPath()
        try makeTree(entries, in: folder)
        return folder
    }

    private func plans(_ pairs: [(String, String)], in folder: URL) throws -> [SequentialRename] {
        let parent = try OrganizationIdentity(of: folder, directory: true)
        return try pairs.map { from, to in
            let source = folder.appending(path: from)
            return SequentialRename(
                source: source, destinationName: to, sourceStamp: try FileStamp(of: source, includingIdentity: true),
                parentIdentity: parent)
        }
    }

    private func run(_ changes: [SequentialRename], engine: JobEngine) async -> BatchOutcome {
        let request = OperationRequest(
            op: .folderRename, options: .sequentialRename(changes), inputs: changes.map(\.source))
        let batch = OperationPlanner.batch(for: request, settings: Settings())
        return await engine.run(batch, settings: Settings()) { _ in }
    }

    private func download(_ name: String, _ sidecars: [String] = [], in root: URL) throws -> DownloadedRenameTarget {
        let primary = root.appending(path: name)
        let companions = sidecars.map { root.appending(path: $0) }
        var stamps: [URL: FileStamp] = [:]
        for url in [primary] + companions { stamps[url] = try FileStamp(of: url, includingIdentity: true) }
        return DownloadedRenameTarget(primary: primary, sidecars: companions, stamps: stamps)
    }

    @Test func downloadsOnlyFreeSelectedNamesIncludingCompanions() async throws {
        let root = try fixture([
            "1.mp4": "first", "1.ja.vtt": "sub1", "2.mp4": "second", "2.ja.vtt": "sub2",
            "third.mp4": "third", "unrelated.mp4": "keep",
        ])
        let first = try download("1.mp4", ["1.ja.vtt"], in: root)
        let second = try download("2.mp4", ["2.ja.vtt"], in: root)
        let third = try download("third.mp4", in: root)
        var settings = FolderSettings()
        settings.renameExclusions.files = "*.mp4"
        let single = try RenameInventory(scope: .downloadedItems([second]), settings: settings)
        let blocked = try single.preview(sequence: .init())
        #expect(blocked.collisions == [second.primary])
        #expect(!blocked.canRun)
        let inventory = try RenameInventory(scope: .downloadedItems([second, first, third]), settings: settings)
        let preview = try inventory.preview(sequence: .init())
        try #require(preview.canRun)
        #expect(preview.plans.map(\.newName) == ["1.mp4", "2.mp4", "3.mp4"])
        #expect(preview.changedCount == 3)
        #expect(preview.changes.map(\.destinationName) == ["1.mp4", "1.ja.vtt", "2.mp4", "2.ja.vtt", "3.mp4"])
        let engine = try JobEngine(supportDirectory: TestTemporaryFolders.makeFolder(), concurrency: 1)
        let outcome = await run(preview.changes, engine: engine)
        let record = try #require(outcome.record)
        for (name, text) in [
            "1.mp4": "second", "1.ja.vtt": "sub2", "2.mp4": "first", "2.ja.vtt": "sub1",
            "3.mp4": "third", "unrelated.mp4": "keep",
        ] {
            #expect(try String(contentsOf: root.appending(path: name), encoding: .utf8) == text)
        }
        #expect(try await engine.undo(record.id) == Array(repeating: .restored, count: 5))
        #expect(preview.changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.source.path) })
    }

    @Test func sidecarsKeepFullSuffixAndReserveNamesForBothModes() throws {
        let root = try fixture([
            "Clip.final.mkv": "clip", "Clip.final.en.srt": "English", "Clip.final.live_chat.json": "{}",
            "Title.mp4": "title", "Title.ja.vtt": "Japanese", "1.ja.vtt": "existing",
        ])
        let clip = try download("Clip.final.mkv", ["Clip.final.en.srt", "Clip.final.live_chat.json"], in: root)
        let title = try download("Title.mp4", ["Title.ja.vtt"], in: root)
        let inventory = try RenameInventory(scope: .downloadedItems([clip, title]), settings: FolderSettings())
        let sorted = try inventory.preview(sequence: .init())
        #expect(sorted.canRun)
        #expect(
            sorted.changes.map(\.destinationName) == ["1.mkv", "1.en.srt", "1.live_chat.json", "2.mp4", "2.ja.vtt"])
        let firstID = try #require(sorted.changes.first?.companionGroupID)
        let secondID = try #require(sorted.changes.last?.companionGroupID)
        #expect(firstID != secondID)
        #expect(sorted.changes.map(\.companionGroupID) == [firstID, firstID, firstID, secondID, secondID])
        let reversed = try inventory.preview(sequence: .init(), order: .downloadOrder, descending: true)
        #expect(reversed.collisions == [title.primary])
        #expect(!reversed.canRun)
        let edited = try inventory.preview(rules: RenameRules(find: "Title", replacement: "1"))
        #expect(edited.collisions == [title.primary])
        #expect(!edited.canRun)
        #expect(try String(contentsOf: root.appending(path: "1.ja.vtt"), encoding: .utf8) == "existing")
        try makeTree(["Title.en.srt": "other language"], in: root)
        let other = try download("Title.mp4", ["Title.en.srt"], in: root)
        let joined = try RenameInventory(scope: .downloadedItems([clip, other]), settings: FolderSettings())
        let duplicate = try joined.preview(rules: RenameRules(find: "Title", replacement: "Clip.final"))
        #expect(duplicate.collisions == [clip.primary, other.primary])
        #expect(!duplicate.canRun)
    }

    @Test func oneUndoRestoresContinuousNumberingAcrossDestinations() async throws {
        let root = try fixture(["A/a.mp4": "one", "B/b.mp4": "two", "B/1.mp4": "unrelated"])
        let targets = try [download("A/a.mp4", in: root), download("B/b.mp4", in: root)]
        let inventory = try RenameInventory(scope: .downloadedItems(targets), settings: FolderSettings())
        let preview = try inventory.preview(sequence: .init())
        try #require(preview.canRun)
        let engine = try JobEngine(supportDirectory: TestTemporaryFolders.makeFolder(), concurrency: 1)
        let outcome = await run(preview.changes, engine: engine)
        let record = try #require(outcome.record)
        #expect(record.outputPaths == ["A/1.mp4", "B/2.mp4"].map { root.appending(path: $0).path })
        #expect(try listing(folderURL(root, "A")) == ["1.mp4"])
        #expect(try listing(folderURL(root, "B")) == ["1.mp4", "2.mp4"])
        #expect(try await engine.undo(record.id) == [.restored, .restored])
        #expect(try listing(folderURL(root, "A")) == ["a.mp4"])
        #expect(try listing(folderURL(root, "B")) == ["1.mp4", "b.mp4"])
        #expect(try String(contentsOf: root.appending(path: "B/1.mp4"), encoding: .utf8) == "unrelated")
    }

    @Test(arguments: [true, false])
    func unchangedDownloadCompanionMustStillMatchPreview(videoUnchanged: Bool) async throws {
        let video = videoUnchanged ? "1.mp4" : "Title.mp4"
        let subtitle = videoUnchanged ? "Title.ja.vtt" : "1.ja.vtt"
        let root = try fixture([video: "video", subtitle: "captions"])
        let pair = try download(video, [subtitle], in: root)
        let source = MediaSource(
            id: "clip", webpageURL: root, title: "Title", duration: nil, resolutions: [], subtitles: [],
            isPlaylistEntry: false)
        let target = DownloadedRenameTarget(
            primary: pair.primary, sidecars: pair.sidecars, stamps: pair.stamps,
            selection: MediaDownloadSelection(source: source, subtitle: .init(language: "ja", automatic: false)))
        let inventory = try RenameInventory(scope: .downloadedItems([target]), settings: FolderSettings())
        let preview = try inventory.preview(sequence: .init())
        try #require(preview.canRun)
        let moving = root.appending(path: videoUnchanged ? subtitle : video)
        let fixed = root.appending(path: videoUnchanged ? video : subtitle)
        try #require(preview.changes.map(\.source) == [moving])
        let saved = root.appending(path: "saved")
        try FileManager.default.moveItem(at: fixed, to: saved)
        try FileManager.default.copyItem(at: saved, to: fixed)
        let engine = try JobEngine(supportDirectory: TestTemporaryFolders.makeFolder(), concurrency: 1)
        let stale = await run(preview.changes, engine: engine)
        #expect(stale.outcomes == [.skipped(.changedSinceScan)])
        #expect(stale.record == nil)
        #expect(pair.stamps[moving]?.matchesIdentity(moving.path) == true)
        try FileManager.default.removeItem(at: fixed)
        try FileManager.default.moveItem(at: saved, to: fixed)
        let valid = await run(preview.changes, engine: engine)
        let record = try #require(valid.record)
        #expect(record.outputPaths == [root.appending(path: videoUnchanged ? "1.ja.vtt" : "1.mp4").path])
        #expect(try await engine.undo(record.id) == [.restored])
        #expect(pair.stamps.allSatisfy { $0.value.matchesIdentity($0.key.path) })
    }

    @Test(arguments: [false, true])
    func companionUndoAfterReopeningSkipsOnlyLinkedChains(occupied: Bool) async throws {
        let root = try fixture([
            "Title.mp4": "original", "Title.ja.vtt": "sub", "1.mp4": "next", "1.en.srt": "next sub",
            "Independent.m4a": "music",
        ])
        let targets = try [
            download("Title.mp4", ["Title.ja.vtt"], in: root), download("1.mp4", ["1.en.srt"], in: root),
            download("Independent.m4a", in: root),
        ]
        let inventory = try RenameInventory(scope: .downloadedItems(targets), settings: FolderSettings())
        let changes = try inventory.preview(sequence: .init()).changes
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let outcome = await run(changes, engine: engine)
        let record = try #require(outcome.record)
        let conflict = root.appending(path: occupied ? "Title.ja.vtt" : "1.ja.vtt")
        try Data("new contents".utf8).write(to: conflict)
        let reopened = HistoryStore(supportDirectory: support)
        let skipped = UndoOutcome.skipped(occupied ? .undoOriginalOccupied : .undoOutputChanged, path: conflict.path)
        #expect(try await reopened.undo(record.id) == [.restored, skipped, skipped, skipped, skipped])
        #expect(!FileManager.default.fileExists(atPath: targets[0].primary.path))
        for (name, text) in [
            "1.mp4": "original", "1.ja.vtt": occupied ? "sub" : "new contents", "2.mp4": "next",
            "2.en.srt": "next sub", "Independent.m4a": "music",
        ] {
            #expect(try String(contentsOf: root.appending(path: name), encoding: .utf8) == text)
        }
        #expect(try String(contentsOf: conflict, encoding: .utf8) == "new contents")
    }

    @Test func createdFileIdentityRejectsReplacementsAndEditsBeforePreview() async throws {
        let root = try fixture(["other.mp4": "other"])
        let staged = try fixture(["video": "aaa", "subtitle": "subtitle"])
        let work = WorkItem(inputs: []) { _ in
            .created(
                in: root,
                outputs: [
                    StagedFile(url: staged.appending(path: "video"), name: "Title.mp4", check: .text(.utf8)),
                    StagedFile(url: staged.appending(path: "subtitle"), name: "Title.ja.vtt", check: .text(.utf8)),
                ])
        }
        let engine = try JobEngine(supportDirectory: TestTemporaryFolders.makeFolder(), concurrency: 1)
        let outcome = await engine.run(Batch(operation: .folderDownloadMedia, items: [work]), settings: Settings()) {
            _ in
        }
        let target = try download("Title.mp4", ["Title.ja.vtt"], in: root)
        let subtitle = try #require(target.sidecars.first)
        let expected = try #require(target.stamps[target.primary])
        #expect(outcome.details.first?.outputStamps == target.stamps)
        #expect(
            outcome.record?.items == [
                .derived(output: target.primary.path, stamp: expected),
                .derived(output: subtitle.path, stamp: target.stamps[subtitle]),
            ])
        let edited = try download("other.mp4", in: root)
        try Data("different length".utf8).write(to: edited.primary)
        try Data("bbb".utf8).write(to: target.primary, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: expected.modified], ofItemAtPath: target.primary.path)
        let replacement = try FileStamp(of: target.primary, includingIdentity: true)
        #expect(!expected.hasSameIdentity(as: replacement))
        let inventory = try RenameInventory(scope: .downloadedItems([target, edited]), settings: FolderSettings())
        let preview = try inventory.preview(sequence: .init())
        #expect(preview.excluded == 2)
        #expect(preview.plans.isEmpty)
        #expect(!preview.canRun)
    }

    @Test(arguments: [false, true])
    func missingDownloadIdentitiesExcludePrimariesAndSidecars(omitStamp: Bool) throws {
        let root = try fixture(["Title.mp4": "video", "Title.ja.vtt": "subtitle"])
        let primary = root.appending(path: "Title.mp4")
        let subtitle = root.appending(path: "Title.ja.vtt")
        var stamps: [URL: FileStamp] = [:]
        if !omitStamp {
            for url in [primary, subtitle] { stamps[url] = try FileStamp(of: url, includingIdentity: false) }
        }
        func preview() throws -> RenamePreview {
            let target = DownloadedRenameTarget(primary: primary, sidecars: [subtitle], stamps: stamps)
            let inventory = try RenameInventory(scope: .downloadedItems([target]), settings: FolderSettings())
            return try inventory.preview(sequence: .init())
        }
        let excluded = try preview()
        #expect(excluded.plans.isEmpty)
        #expect(excluded.changes.isEmpty)
        stamps[primary] = try FileStamp(of: primary, includingIdentity: true)
        #expect(try preview().changes.map(\.source) == [primary])
    }

    @Test(arguments: [("ſ", "s"), ("ß", "ss"), ("ς", "σ"), ("é", "e\u{301}"), ("ı", "i")])
    func sidecarCollisionMatchesVolumeLookup(existing: String, prefix: String) throws {
        let root = try fixture(["A.mp4": "video", "A.ja.vtt": "subtitle", existing + "1.ja.vtt": "occupied"])
        let target = try download("A.mp4", ["A.ja.vtt"], in: root)
        let inventory = try RenameInventory(scope: .downloadedItems([target]), settings: FolderSettings())
        var sequence = RenameRules.Sequence()
        sequence.prefix = prefix
        let preview = try inventory.preview(sequence: sequence)
        let destination = prefix + "1.ja.vtt"
        try #require(preview.changes.last?.destinationName == destination)
        let occupied = FileManager.default.fileExists(atPath: root.appending(path: destination).path)
        #expect(preview.collisions == (occupied ? [target.primary] : []))
        #expect(preview.canRun == !occupied)
    }

    @Test func unicodeFoldedChainCommitsAndUndoesTogether() async throws {
        let root = try fixture(["A": "first", "ſ1": "second"])
        let folded = FileManager.default.fileExists(atPath: root.appending(path: "s1").path)
        #expect(try FileCommitter.isCaseOnlyChange(from: "ſ1", to: "s1", in: root) == folded)
        let changes = try plans([("A", "s1"), ("ſ1", "B")], in: root)
        let engine = try JobEngine(supportDirectory: TestTemporaryFolders.makeFolder(), concurrency: 1)
        let outcome = await run(changes, engine: engine)
        let record = try #require(outcome.record)
        #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.destination.path) })
        #expect(try await engine.undo(record.id) == [.restored, .restored])
        #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.source.path) })
    }

    @Test func downloadedSidecarsMustMatchTheStemFolderAndStamp() throws {
        let root = try fixture([
            "A.mp4": "main", "A.vtt": "good", "A.old.srt": "old", "AB.vtt": "other", "B/A.vtt": "other",
            "missing": "removed",
        ])
        let alias = root.appending(path: "A.link.vtt")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: root.appending(path: "A.vtt"))
        let target = try download("A.mp4", ["A.vtt", "A.old.srt", "AB.vtt", "B/A.vtt", "A.link.vtt"], in: root)
        let link = try download("A.link.vtt", in: root)
        let missing = try download("missing", in: root)
        try FileManager.default.removeItem(at: missing.primary)
        try Data("changed".utf8).write(to: root.appending(path: "A.old.srt"))
        let inventory = try RenameInventory(
            scope: .downloadedItems([target, link, missing]),
            settings: FolderSettings())
        let preview = try inventory.preview(sequence: .init())
        #expect(preview.excluded == 2)
        #expect(preview.changes.map(\.destinationName) == ["1.mp4", "1.vtt"])
    }

    @Test func cachedOrderingPreservesLogicalPathsAndRespondsToNewRules() throws {
        let root = try TestTemporaryFolders.makeFolder(in: URL(fileURLWithPath: "/tmp", isDirectory: true))
        try makeTree(["b.mp4": "b", "a.mp4": "aa", "c.mp4": "ccc", ".hidden": "hidden"], in: root)
        let names = ["c.mp4", "a.mp4", "b.mp4"]
        for (offset, name) in names.enumerated() {
            let date = Date(timeIntervalSince1970: 1_600_000_000 + Double(offset) * 60)
            try FileManager.default.setAttributes([.creationDate: date], ofItemAtPath: root.appending(path: name).path)
        }
        let targets = try names.map { try download($0, in: root) }
        let listing = try RenameInventory(scope: .contents(root), settings: FolderSettings())
        #expect(throws: EngineError.self) { try listing.preview(order: .downloadOrder) }
        for order in [RenameInventory.Order.created, .size, .downloadOrder] {
            let scope: RenameScope = order == .downloadOrder ? .downloadedItems(targets) : .contents(root)
            let cached = try RenameInventory(scope: scope, settings: FolderSettings())
            let original = try cached.preview(sequence: .init(), order: order)
            let expected = order == .size ? ["b.mp4", "a.mp4", "c.mp4"] : names
            #expect(original.plans.map(\.url.path) == expected.map { root.path + "/" + $0 })
            var sequence = RenameRules.Sequence()
            sequence.prefix = "take"
            sequence.separator = "-"
            sequence.start = 5
            sequence.step = 3
            sequence.padding = .fixed(2)
            let revised = try cached.preview(sequence: sequence, order: order)
            let fresh = try RenameInventory(scope: scope, settings: FolderSettings())
            #expect(revised.plans.map(\.url.lastPathComponent) == expected)
            #expect(revised.plans.map(\.newName) == ["take-05.mp4", "take-08.mp4", "take-11.mp4"])
            #expect(try fresh.preview(sequence: sequence, order: order).changes == revised.changes)
            let descending = try cached.preview(order: order, descending: true)
            #expect(descending.plans.map(\.url.lastPathComponent) == Array(expected.reversed()))
        }
    }

    @Test func numericWidthsBoundsAndSpacing() throws {
        var sequence = RenameRules.Sequence()
        #expect(try (0..<3).map { try sequence.stem(index: $0, count: 3) } == ["1", "2", "3"])
        sequence.start = 0
        sequence.step = 12
        sequence.padding = .automatic
        #expect(try sequence.stem(index: 0, count: 10) == "000")
        #expect(try sequence.stem(index: 9, count: 10) == "108")
        sequence.padding = .fixed(2)
        sequence.prefix = "clip"
        sequence.separator = "_"
        #expect(try sequence.stem(index: 0, count: 10) == "clip_00")
        #expect(try sequence.stem(index: 9, count: 10) == "clip_108")
        sequence.start = 999_999
        sequence.step = 1_000
        sequence.padding = .fixed(10)
        #expect(try sequence.stem(index: 1, count: 2) == "clip_0001000999")
        #expect(throws: EngineError.self) { try sequence.stem(index: Int.max - 1, count: Int.max) }
        sequence.step = 0
        #expect(throws: EngineError.self) { try sequence.stem(index: 0, count: 1) }
        sequence.step = 1
        sequence.start = -1
        #expect(throws: EngineError.self) { try sequence.stem(index: 0, count: 1) }
    }

    @Test func bijectiveLettersCrossDigitBoundaries() throws {
        var sequence = RenameRules.Sequence()
        for (ordinal, expected) in [(1, "a"), (26, "z"), (27, "aa"), (52, "az"), (53, "ba"), (702, "zz"), (703, "aaa")]
        {
            sequence.style = .lowercase
            #expect(try sequence.stem(index: ordinal - 1, count: 703) == expected)
            sequence.style = .uppercase
            #expect(try sequence.stem(index: ordinal - 1, count: 703) == expected.uppercased())
        }
    }

    @Test func compoundSuffixesAndExtensionlessNames() throws {
        let root = try fixture(["a.tar.gz": "", "b.tar.xz": "", "c.tar.bz2": "", "d.TAR.ZST": "", "README": ""])
        let inventory = try RenameInventory(scope: .contents(root), settings: FolderSettings())
        let preview = try inventory.preview(sequence: .init())
        #expect(preview.plans.map(\.newName) == ["1.tar.gz", "2.tar.xz", "3.tar.bz2", "4.TAR.ZST", "5"])
        var letters = RenameRules.Sequence()
        letters.style = .lowercase
        #expect(try inventory.preview(sequence: letters).plans.last?.newName == "e")
    }

    @Test func directorySnapshotSortsAndFiltersPlainEntriesOnly() throws {
        let root = try fixture([
            "clip_10.mp4": "ab", "clip_2.mp4": "a", "extra.mov": "cd", "photo.jpg": "12345",
            "notes/": "", "Tool.app/": "", "doc.rtfd/": "", ".hidden": "", ".DS_Store": "",
            "skip.mp4": "", "pkg.zip.001": "", "node_modules/": "", "ignored.log": "",
        ])
        try FileManager.default.createSymbolicLink(
            at: root.appending(path: "alias.mp4"), withDestinationURL: root.appending(path: "clip_2.mp4"))
        try FileManager.default.createSymbolicLink(
            at: root.appending(path: "folderAlias"), withDestinationURL: root.appending(path: "notes"))
        try #require(mkfifo(root.appending(path: "pipe").path, 0o600) == 0)
        let files = ["clip_2.mp4", "clip_10.mp4", "extra.mov", "photo.jpg"]
        for (index, name) in files.enumerated() {
            let created = Date(timeIntervalSince1970: 1_600_000_000 + Double([2, 3, 1, 0][index]) * 60)
            let modified = Date(timeIntervalSince1970: 1_700_000_000 + Double([1, 0, 2, 1][index]) * 60)
            try FileManager.default.setAttributes(
                [.creationDate: created, .modificationDate: modified], ofItemAtPath: root.appending(path: name).path)
        }
        var settings = FolderSettings()
        settings.scanExclusions.extensions = ".log"
        settings.renameExclusions.files = "skip.*"
        let inventory = try RenameInventory(scope: .contents(root), settings: settings)
        func names(
            _ order: RenameInventory.Order, descending: Bool = false, filter: RenameInventory.Filter = .all
        ) throws -> [String] {
            try inventory.preview(order: order, descending: descending, filter: filter).plans.map(
                \.url.lastPathComponent)
        }
        #expect(try names(.name) == files)
        #expect(try names(.name, descending: true) == Array(files.reversed()))
        #expect(try names(.modified) == [files[1], files[0], files[3], files[2]])
        #expect(try names(.modified, descending: true) == [files[2], files[0], files[3], files[1]])
        #expect(try names(.created) == [files[3], files[2], files[0], files[1]])
        #expect(try names(.created, descending: true) == [files[1], files[0], files[2], files[3]])
        #expect(try names(.size) == files)
        #expect(try names(.size, descending: true) == [files[3], files[1], files[2], files[0]])
        #expect(try names(.name, filter: .kind(.video)) == Array(files.prefix(3)))
        #expect(try names(.name, filter: .fileExtension("mp4")) == Array(files.prefix(2)))
        #expect(inventory.kinds == [.video, .image])
        #expect(inventory.extensions == ["jpg", "mov", "mp4"])
        let including = try inventory.preview(includeFolders: true)
        #expect(including.plans.map(\.url.lastPathComponent) == [files[0], files[1], files[2], "notes", files[3]])
        #expect(including.excluded == 11)
    }

    @Test func noOpAndExcludedOccupantsDisableExactNumbering() throws {
        let root = try fixture(["1.mp4": "keep", "2.mp4": "second"])
        let all = try RenameInventory(scope: .contents(root), settings: FolderSettings())
        #expect(try !all.preview(sequence: .init()).canRun)
        var settings = FolderSettings()
        settings.renameExclusions.files = "1.mp4"
        let excluded = try RenameInventory(scope: .contents(root), settings: settings)
        let preview = try excluded.preview(sequence: .init())
        #expect(!preview.canRun)
        #expect(preview.collisions.map(\.lastPathComponent) == ["2.mp4"])
        #expect(preview.plans.map(\.newName) == ["1.mp4"])
    }

    @Test func swapsCyclesChainsAndSeededPermutationsUndoAndReapply() async throws {
        var random = SeededRandom(seed: 7_035)
        var permutations = [[2, 1], [2, 3, 1], [2, 3, 4]]
        for length in 4...10 { permutations.append(Array(1...length).shuffled(using: &random)) }
        for order in permutations {
            let names = (1...order.count).map { "\($0).mp4" }
            let root = try fixture(Dictionary(uniqueKeysWithValues: names.map { ($0, $0) }))
            let support = try TestTemporaryFolders.makeFolder()
            let engine = try JobEngine(supportDirectory: support, concurrency: 2)
            let pairs = zip(names, order).compactMap { source, number in
                source == "\(number).mp4" ? nil : (source, "\(number).mp4")
            }
            let changes = try plans(pairs, in: root)
            if changes.isEmpty {
                let unchanged = await run(changes, engine: engine)
                #expect(unchanged.outcomes.isEmpty)
                #expect(unchanged.record == nil)
                #expect(try listing(root) == names.sorted())
                continue
            }
            for _ in 0..<2 {
                let outcome = await run(changes, engine: engine)
                #expect(outcome.inputs == changes.map { [$0.source] })
                #expect(outcome.outcomes == changes.map { .succeeded(outputs: [$0.destination], warnings: []) })
                #expect(outcome.details.count == changes.count)
                for (detail, change) in zip(outcome.details, changes) {
                    #expect(detail.inputStamps == [change.source: change.sourceStamp])
                    #expect(detail.outputStamps == [change.destination: change.sourceStamp])
                }
                let record = try #require(outcome.record)
                #expect(record.outputPaths == changes.map(\.destination.path))
                #expect(try listing(root) == order.map { "\($0).mp4" }.sorted())
                for change in changes {
                    #expect(change.sourceStamp.matchesIdentity(change.destination.path))
                    #expect(
                        try String(contentsOf: change.destination, encoding: .utf8) == change.source.lastPathComponent)
                }
                let restored = try await engine.undo(record.id)
                #expect(restored == Array(repeating: .restored, count: changes.count))
                #expect(try listing(root) == names.sorted())
                for change in changes {
                    #expect(change.sourceStamp.matchesIdentity(change.source.path))
                    #expect(try String(contentsOf: change.source, encoding: .utf8) == change.source.lastPathComponent)
                }
            }
        }
    }

    @Test func stalePlansRejectOccupantsAndSameSizeReplacementsBeforeAnyMove() async throws {
        let root = try fixture(["a": "a", "b": "b", "x": "x"])
        let engine = try JobEngine(supportDirectory: TestTemporaryFolders.makeFolder(), concurrency: 1)
        let changes = try plans([("x", "y"), ("a", "b"), ("b", "c")], in: root)
        try makeTree(["c": "occupied"], in: root)
        let collision = await run(changes, engine: engine)
        #expect(collision.record == nil)
        #expect(
            collision.outcomes == [
                .failed(.renameGroupAborted), .failed(.renameGroupAborted), .failed(.renameConflict),
            ])
        #expect(try String(contentsOf: root.appending(path: "c"), encoding: .utf8) == "occupied")
        #expect(try listing(root) == ["a", "b", "c", "x"])
        try FileManager.default.removeItem(at: root.appending(path: "c"))
        let source = root.appending(path: "b")
        let original = root.appending(path: "original")
        try FileManager.default.moveItem(at: source, to: original)
        try makeTree(["b": "q"], in: root)
        try FileManager.default.setAttributes(
            [.modificationDate: changes[2].sourceStamp.modified], ofItemAtPath: source.path)
        let stale = await run(changes, engine: engine)
        #expect(stale.inputs == changes.map { [$0.source] })
        #expect(
            stale.outcomes == [.failed(.renameGroupAborted), .failed(.renameGroupAborted), .skipped(.changedSinceScan)])
        #expect(try listing(root) == ["a", "b", "original", "x"])
        #expect(try String(contentsOf: source, encoding: .utf8) == "q")
    }

    @Test func failedSecondMoveRollsBackTheFreeSink() async throws {
        let root = try fixture(["a": "locked", "b": "movable"])
        let source = root.appending(path: "a")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: source.path)
        defer {
            #expect(throws: Never.self) {
                try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: source.path)
            }
        }
        let changes = try plans([("a", "b"), ("b", "c")], in: root)
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let outcome = await run(changes, engine: engine)
        #expect(outcome.record == nil)
        #expect(try listing(root) == ["a", "b"])
        #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.source.path) })
        #expect(try HistoryJournal(supportDirectory: support).loadRenameIntent() == nil)
    }

    @Test func lockedChainUndoRollsBackAndRemainsRetryable() async throws {
        let root = try fixture(["a": "first", "b": "second"])
        let changes = try plans([("a", "b"), ("b", "c")], in: root)
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let outcome = await run(changes, engine: engine)
        let record = try #require(outcome.record)
        let locked = root.appending(path: "c")
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        do {
            defer {
                #expect(throws: Never.self) {
                    try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path)
                }
            }
            let failed = try await engine.undo(record.id)
            #expect(failed.count == 2)
            #expect(failed.contains(.failed(.permissionDenied(.other), path: locked.path)))
            #expect(failed.allSatisfy { if case .failed = $0 { true } else { false } })
            #expect(await engine.history.records == [record])
            #expect(try listing(root) == ["b", "c"])
            #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.destination.path) })
            #expect(try HistoryJournal(supportDirectory: support).loadRenameIntent() == nil)
        }
        #expect(try await engine.undo(record.id) == [.restored, .restored])
        #expect(try listing(root) == ["a", "b"])
        #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.source.path) })
        #expect(await engine.history.records.first?.undone == true)
    }

    @Test func interruptedSwapRestoresOriginalInodesAtEveryBoundary() async throws {
        for completed in 0...3 {
            let root = try fixture(["a": "first", "b": "second"])
            let changes = try plans([("a", "b"), ("b", "a")], in: root)
            let groups = try RenameGroup.partition(changes)
            let support = try TestTemporaryFolders.makeFolder()
            let journal = HistoryJournal(supportDirectory: support)
            try journal.publishRenameIntent(RenameIntent(id: UUID(), groups: groups))
            for step in groups.flatMap(\.steps).prefix(completed) {
                try FileManager.default.moveItem(at: step.source, to: step.destination)
            }
            let reopened = HistoryStore(supportDirectory: support)
            try await reopened.checkAcceptingCommits()
            #expect(try listing(root) == ["a", "b"])
            #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.source.path) })
            #expect(try journal.loadRenameIntent() == nil)
        }
    }

    @Test func recoveryNeverOverwritesUnknownOccupants() async throws {
        let root = try fixture(["a": "a", "b": "b"])
        let changes = try plans([("a", "b"), ("b", "a")], in: root)
        let groups = try RenameGroup.partition(changes)
        let support = try TestTemporaryFolders.makeFolder()
        let journal = HistoryJournal(supportDirectory: support)
        try journal.publishRenameIntent(RenameIntent(id: UUID(), groups: groups))
        let pivot = try #require(groups.first?.steps.first)
        try FileManager.default.moveItem(at: pivot.source, to: pivot.destination)
        try Data("foreign".utf8).write(to: pivot.source)
        let reopened = HistoryStore(supportDirectory: support)
        await #expect(throws: EngineError.renameRecoveryRequired) { try await reopened.checkAcceptingCommits() }
        #expect(try String(contentsOf: pivot.source, encoding: .utf8) == "foreign")
        #expect(pivot.sourceStamp.matchesIdentity(pivot.destination.path))
        #expect(try journal.loadRenameIntent() != nil)
        try await reopened.prepareForTermination()
        #expect(try journal.loadRenameIntent() != nil)
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let blocked = await run(changes, engine: engine)
        #expect(blocked.outcomes == Array(repeating: .failed(.renameRecoveryRequired), count: 2))
        #expect(!blocked.historyFailed)
        try FileManager.default.removeItem(at: pivot.source)
        let retried = await run(changes, engine: engine)
        #expect(retried.outcomes == changes.map { .succeeded(outputs: [$0.destination], warnings: []) })
        #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.destination.path) })
        #expect(try journal.loadRenameIntent() == nil)
    }

    @Test(arguments: [false, true], [false, true])
    func unmarkedEmptyReservationsAreNeverRemoved(directory: Bool, afterPivot: Bool) async throws {
        let root = try fixture(directory ? ["a/first": "1", "b/second": "2"] : ["a": "1", "b": "2"])
        let changes = try plans([("a", "b"), ("b", "a")], in: root)
        let groups = try RenameGroup.partition(changes)
        let support = try TestTemporaryFolders.makeFolder()
        let journal = HistoryJournal(supportDirectory: support)
        try journal.publishRenameIntent(RenameIntent(id: UUID(), groups: groups))
        let pivot = try #require(groups.first?.steps.first)
        if afterPivot { try FileManager.default.moveItem(at: pivot.source, to: pivot.destination) }
        let occupied = afterPivot ? pivot.source : pivot.destination
        if directory {
            try FileManager.default.createDirectory(at: occupied, withIntermediateDirectories: false)
        } else {
            try Data().write(to: occupied, options: .withoutOverwriting)
        }
        let occupant = try FileStamp(of: occupied, includingIdentity: true)
        let store = HistoryStore(supportDirectory: support)
        try await store.flush()
        #expect(occupant.matchesIdentity(occupied.path))
        if afterPivot {
            await #expect(throws: EngineError.renameRecoveryRequired) { try await store.checkAcceptingCommits() }
            #expect(pivot.sourceStamp.matchesIdentity(pivot.destination.path))
            #expect(try journal.loadRenameIntent() != nil)
            try FileManager.default.removeItem(at: occupied)
            try await store.checkAcceptingCommits()
        }
        #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.source.path) })
        #expect(try journal.loadRenameIntent() == nil)
    }

    @Test func unmovedCaseOnlyIntentDoesNotTouchLockedOriginal() async throws {
        let root = try fixture(["A.mp4": "original"])
        let changes = try plans([("A.mp4", "a.mp4")], in: root)
        let original = try #require(changes.first).source
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: original.path)
        defer {
            #expect(throws: Never.self) {
                try FileManager.default.setAttributes([.immutable: false], ofItemAtPath: original.path)
            }
        }
        let support = try TestTemporaryFolders.makeFolder()
        let journal = HistoryJournal(supportDirectory: support)
        try journal.publishRenameIntent(RenameIntent(id: UUID(), groups: RenameGroup.partition(changes)))
        let store = HistoryStore(supportDirectory: support)
        try await store.checkAcceptingCommits()
        #expect(try journal.loadRenameIntent() == nil)
        #expect(try listing(root) == ["A.mp4"])
        #expect(changes[0].sourceStamp.matchesIdentity(original.path))
    }

    @Test(arguments: [false, true])
    func nestedSelectionsAreRejectedBeforeAnyMove(throughAlias: Bool) async throws {
        let root = try fixture(["A/inside/B/note": "preserve", "AB/": ""])
        let ancestor = folderURL(root, "A")
        let alias = root.appending(path: "alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: ancestor)
        let parent = folderURL(throughAlias ? alias : ancestor, "inside")
        let child = folderURL(parent, "B")
        #expect(throws: EngineError.nestedRenameTargets) {
            try RenameInventory(scope: .folders([child, ancestor]), settings: FolderSettings())
        }
        #expect(try RenameRules(prefix: "new").plans(for: [ancestor, folderURL(root, "AB")]).count == 2)
        let changes = try plans([("A", "1")], in: root) + plans([("B", "2")], in: parent)
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let outcome = await run(changes, engine: engine)
        #expect(outcome.outcomes == [.failed(.nestedRenameTargets), .failed(.renameGroupAborted)])
        let classic = changes.map { RenamePlan(url: $0.source, newName: $0.destinationName) }
        let result = try await runOperation(.folderRename, .rename(classic), inputs: classic.map(\.url))
        #expect(result.outcomes == [.failed(.nestedRenameTargets), .failed(.nestedRenameTargets)])
        #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.source.path) })
        #expect(try HistoryJournal(supportDirectory: support).loadRenameIntent() == nil)
    }

    @Test func classicPreviewRejectsAReplacedSourceWithTheSameSizeAndDate() async throws {
        let root = try fixture(["before.txt": "aaa"])
        let inventory = try RenameInventory(scope: .contents(root), settings: FolderSettings())
        let preview = try inventory.preview(rules: RenameRules(prefix: "after-"))
        let plan = try #require(preview.plans.first)
        let stamp = try #require(plan.sourceStamp)
        try FileManager.default.moveItem(at: plan.url, to: root.appending(path: "kept"))
        try Data("bbb".utf8).write(to: plan.url)
        try FileManager.default.setAttributes([.modificationDate: stamp.modified], ofItemAtPath: plan.url.path)
        let outcome = try await runOperation(.folderRename, .rename(preview.plans), inputs: [plan.url])
        #expect(outcome.outcomes == [.skipped(.changedSinceScan)])
        #expect(outcome.record == nil)
        #expect(try listing(root) == ["before.txt", "kept"])
        #expect(try String(contentsOf: plan.url, encoding: .utf8) == "bbb")
    }

    @Test func undoSkipsWholeEditedCycleAndOccupiedChainButRestoresIndependentFiles() async throws {
        let root = try fixture(["a": "a", "b": "b", "c": "c", "d": "d", "x": "x"])
        let changes = try plans([("a", "b"), ("b", "a"), ("c", "d"), ("d", "e"), ("x", "y")], in: root)
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 2)
        let outcome = await run(changes, engine: engine)
        let record = try #require(outcome.record)
        try makeTree(["a": "edited", "c": "occupied"], in: root)
        let reopened = HistoryStore(supportDirectory: support)
        let results = try await reopened.undo(record.id)
        let changed = UndoOutcome.skipped(.undoOutputChanged, path: root.appending(path: "a").path)
        let occupied = UndoOutcome.skipped(.undoOriginalOccupied, path: root.appending(path: "c").path)
        #expect(results == [.restored, occupied, occupied, changed, changed])
        for (name, text) in ["a": "edited", "b": "a", "c": "occupied", "d": "c", "e": "d", "x": "x"] {
            #expect(try String(contentsOf: root.appending(path: name), encoding: .utf8) == text)
        }
        #expect(try listing(root) == ["a", "b", "c", "d", "e", "x"])
    }

    @Test func directorySnapshotsStayRelativeThroughRenameAndStillDetectEdits() async throws {
        let root = try fixture(["Alpha/keep.txt": "original", "Beta/keep.txt": "original"])
        let selection = ["Alpha", "Beta"].map { folderURL(root, $0) }
        let inventory = try RenameInventory(scope: RenameScope(selection: selection), settings: FolderSettings())
        let changes = try inventory.preview(sequence: .init()).changes
        let engine = try JobEngine(supportDirectory: TestTemporaryFolders.makeFolder(), concurrency: 1)
        let outcome = await run(changes, engine: engine)
        let first = try #require(outcome.record)
        #expect(try await engine.undo(first.id) == [.restored, .restored])
        #expect(try listing(root) == ["Alpha", "Beta"])
        let repeated = await run(changes, engine: engine)
        let next = try #require(repeated.record)
        let changed = root.appending(path: "2/keep.txt")
        try Data("external changes".utf8).write(to: changed)
        #expect(
            try await engine.undo(next.id) == [
                .skipped(.undoOutputChanged, path: root.appending(path: "2").path), .restored,
            ])
        #expect(try String(contentsOf: changed, encoding: .utf8) == "external changes")
        #expect(try listing(root) == ["2", "Alpha"])
    }

    @Test func undoRestoresLongJapaneseOriginalNameAfterReopening() async throws {
        let original = String(repeating: "映", count: 90) + ".mp4"
        let root = try fixture([original: "movie"])
        let inventory = try RenameInventory(scope: .contents(root), settings: FolderSettings())
        let preview = try inventory.preview(sequence: .init())
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let outcome = await run(preview.changes, engine: engine)
        let record = try #require(outcome.record)
        #expect(try listing(root) == ["1.mp4"])
        let reopened = HistoryStore(supportDirectory: support)
        #expect(try await reopened.undo(record.id) == [.restored])
        #expect(try listing(root) == [original])
        #expect(try String(contentsOf: root.appending(path: original), encoding: .utf8) == "movie")
    }

    @Test(.enabled("Requires disk-image creation", { try TestDiskImage.probe() }))
    func editNameNumbersCaseSensitiveCollisions() throws {
        let volume = try TestDiskImage(filesystem: "Case-sensitive APFS")
        defer { #expect(throws: Never.self) { try volume.close() } }
        let root = folderURL(volume.mount.resolvingSymlinksInPath(), "classic")
        try makeTree(["A.txt": "source", "a.txt": "occupied"], in: root)
        let rules = RenameRules(find: "A", replacement: "a")
        let inventory = try RenameInventory(scope: .contents(root), settings: FolderSettings())
        let preview = try inventory.preview(rules: rules)
        let source = root.appending(path: "A.txt")
        #expect(preview.changes.map(\.source) == [source])
        #expect(preview.changes.map(\.destinationName) == ["a (2).txt"])
        #expect(try rules.plans(for: [source]).map(\.newName) == ["a (2).txt"])
    }

    @Test func caseOnlySequenceChangeMaintainsIdentityAndSpelling() async throws {
        let root = try fixture(["A.mp4": "first", "B.mp4": "second"])
        var sequence = RenameRules.Sequence()
        sequence.style = .lowercase
        let inventory = try RenameInventory(scope: .contents(root), settings: FolderSettings())
        let preview = try inventory.preview(sequence: sequence)
        #expect(preview.canRun)
        let engine = try JobEngine(supportDirectory: TestTemporaryFolders.makeFolder(), concurrency: 1)
        let outcome = await run(preview.changes, engine: engine)
        let record = try #require(outcome.record)
        #expect(try listing(root) == ["a.mp4", "b.mp4"])
        #expect(preview.changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.destination.path) })
        #expect(try await engine.undo(record.id) == [.restored, .restored])
        #expect(try listing(root) == ["A.mp4", "B.mp4"])
    }

    @Test func movedParentCannotAuthorizeAnIdenticalSourceInAnotherDirectory() async throws {
        let root = try fixture(["original/a": "same"])
        let folder = folderURL(root, "original")
        let changes = try plans([("a", "b")], in: folder)
        let other = folderURL(root, "other")
        try FileManager.default.moveItem(at: folder, to: other)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        try FileManager.default.moveItem(at: other.appending(path: "a"), to: folder.appending(path: "a"))
        let engine = try JobEngine(supportDirectory: TestTemporaryFolders.makeFolder(), concurrency: 1)
        let result = await run(changes, engine: engine)
        #expect(result.outcomes == [.skipped(.changedSinceScan)])
        #expect(try listing(folder) == ["a"])
    }

    @Test func logicalRenameRecordsCanUndoASwapWithoutPivotHistory() async throws {
        let root = try fixture(["a": "second", "b": "first"])
        let changes = try plans([("a", "b"), ("b", "a")], in: root)
        let history = HistoryStore(supportDirectory: try TestTemporaryFolders.makeFolder())
        let id = UUID()
        let entries = changes.map { move in
            CommitRecord.renamed(from: move.destination.path, to: move.source.path, stamp: move.sourceStamp)
        }
        try await history.record(entries, batch: id, operation: .folderRename)
        #expect(try await history.undo(id) == [.restored, .restored])
        #expect(try String(contentsOf: root.appending(path: "a"), encoding: .utf8) == "first")
        #expect(try String(contentsOf: root.appending(path: "b"), encoding: .utf8) == "second")
    }

    @Test func durableSnapshotWinsIfCrashPrecedesIntentCleanup() async throws {
        let root = try fixture(["a": "first", "b": "second"])
        let changes = try plans([("a", "b"), ("b", "a")], in: root)
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let outcome = await run(changes, engine: engine)
        let record = try #require(outcome.record)
        var journal = HistoryJournal(supportDirectory: support)
        let snapshot = try journal.load()
        let id = try #require(snapshot.lastRenameID)
        try journal.publishRenameIntent(RenameIntent(id: id, groups: RenameGroup.partition(changes)))
        let reopened = HistoryStore(supportDirectory: support)
        try await reopened.checkAcceptingCommits()
        #expect(try journal.loadRenameIntent() == nil)
        #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.destination.path) })
        #expect(try await reopened.undo(record.id) == [.restored, .restored])
    }

    @Test func cancellationBeforeFirstMoveLeavesNoJournalOrPivot() async throws {
        let root = try fixture(["a": "first", "b": "second"])
        let changes = try plans([("a", "b"), ("b", "a")], in: root)
        let groups = try RenameGroup.partition(changes)
        let journal = HistoryJournal(supportDirectory: try TestTemporaryFolders.makeFolder())
        await #expect(throws: CancellationError.self) {
            try await FileCommitter().renameGroups(
                groups, id: UUID(), journal: journal, undoing: false,
                cancellation: OSAllocatedUnfairLock(initialState: true))
        }
        #expect(try journal.loadRenameIntent() == nil)
        #expect(try listing(root) == ["a", "b"])
        #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.source.path) })
    }

    @Test(.enabled("Requires disk-image creation", { try TestDiskImage.probe() }))
    func exFATRejectsAnAcyclicSequenceBeforeMovingItsFreeEnd() async throws {
        let volume = try TestDiskImage(filesystem: "ExFAT")
        defer { #expect(throws: Never.self) { try volume.close() } }
        let root = folderURL(volume.mount.resolvingSymlinksInPath(), "chain")
        try makeTree(["a": "first", "b": "second"], in: root)
        let changes = try plans([("a", "b"), ("b", "c")], in: root)
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let outcome = await run(changes, engine: engine)
        #expect(outcome.outcomes == [.failed(.renameGroupAborted), .failed(.renameUnsupportedVolume)])
        #expect(outcome.record == nil)
        #expect(try listing(root) == ["a", "b"])
        #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.source.path) })
        #expect(try HistoryJournal(supportDirectory: support).loadRenameIntent() == nil)
    }

    @Test(.enabled("Requires disk-image creation", { try TestDiskImage.probe() }))
    func classicCaseOnlyRenamesUndoIndependentlyOnExFAT() async throws {
        let volume = try TestDiskImage(filesystem: "ExFAT")
        defer { #expect(throws: Never.self) { try volume.close() } }
        let root = folderURL(volume.mount.resolvingSymlinksInPath(), "classic")
        let originals = ["A.mp4": "first", "A2.mp4": "second"]
        try makeTree(originals, in: root)
        let changes = originals.keys.sorted().map {
            RenamePlan(url: root.appending(path: $0), newName: $0.lowercased())
        }
        let request = OperationRequest(op: .folderRename, options: .rename(changes), inputs: changes.map(\.url))
        let batch = OperationPlanner.batch(for: request, settings: Settings())
        let engine = try JobEngine(supportDirectory: TestTemporaryFolders.makeFolder(), concurrency: 1)
        let outcome = await engine.run(batch, settings: Settings()) { _ in }
        #expect(outcome.record?.items.count == 2)
        #expect(try listing(root) == ["a.mp4", "a2.mp4"])
        #expect(try await engine.undo(batch.id) == [.restored, .restored])
        #expect(try listing(root) == ["A.mp4", "A2.mp4"])
        for (name, value) in originals {
            #expect(try String(contentsOf: root.appending(path: name), encoding: .utf8) == value)
        }
    }

    @Test(
        .enabled("Requires disk-image creation", { try TestDiskImage.probe() }), arguments: ["ExFAT", "MS-DOS FAT32"])
    func swapsRequirePersistentIdentitiesAndExclusiveMoves(filesystem: String) async throws {
        let volume = try TestDiskImage(filesystem: filesystem)
        defer { #expect(throws: Never.self) { try volume.close() } }
        let root = folderURL(volume.mount.resolvingSymlinksInPath(), "renames")
        try makeTree(["a": "first", "b": "second", "probe": "test"], in: root)
        let probe = root.appending(path: "probe")
        let renamed = root.appending(path: "probe-with-a-longer-name")
        let identity = try OrganizationIdentity(of: probe, directory: false)
        let exclusive = renamex_np(probe.path, renamed.path, UInt32(RENAME_EXCL)) == 0
        if !exclusive {
            let failure = errno
            try #require(failure == ENOTSUP || failure == EOPNOTSUPP)
            try #require(Darwin.rename(probe.path, renamed.path) == 0)
        }
        let stable = identity.matches(renamed, directory: false)
        try FileManager.default.removeItem(at: renamed)
        let changes = try plans([("a", "b"), ("b", "a")], in: root)
        let support = try TestTemporaryFolders.makeFolder()
        let engine = try JobEngine(supportDirectory: support, concurrency: 1)
        let outcome = await run(changes, engine: engine)
        if outcome.record != nil {
            #expect(exclusive && stable)
            #expect(changes.allSatisfy { $0.sourceStamp.matchesIdentity($0.destination.path) })
            #expect(try await engine.undo(outcome.batchID) == [.restored, .restored])
        } else {
            #expect(outcome.outcomes.contains(.failed(.renameUnsupportedVolume)))
        }
        #expect(try listing(root) == ["a", "b"])
        #expect(try String(contentsOf: root.appending(path: "a"), encoding: .utf8) == "first")
        #expect(try String(contentsOf: root.appending(path: "b"), encoding: .utf8) == "second")
        #expect(try HistoryJournal(supportDirectory: support).loadRenameIntent() == nil)
    }
}
