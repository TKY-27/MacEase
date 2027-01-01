import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest

@testable import MacEase

@MainActor
final class FinderBackgroundTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/dev/null")
    private var defaults = UserDefaults()

    override func setUp() async throws {
        root = try makeTemporaryFolder()
        defaults = try makeIsolatedDefaults()
    }

    func testCropFillsTheTargetFromTheCenter() {
        XCTAssertEqual(
            FinderBackgroundPicture.centerCrop(
                of: CGSize(width: 400, height: 100), filling: CGSize(width: 200, height: 100)),
            CGRect(x: 100, y: 0, width: 200, height: 100))
        XCTAssertEqual(
            FinderBackgroundPicture.centerCrop(
                of: CGSize(width: 100, height: 400), filling: CGSize(width: 50, height: 50)),
            CGRect(x: 0, y: 150, width: 100, height: 100))
    }

    func testRenderKeepsTheMiddleAtRetinaResolution() throws {
        let rendered = try FinderBackgroundPicture.render(
            stripes(), filling: CGSize(width: 50, height: 50), scale: 2, frosted: false)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(data: rendered))
        XCTAssertEqual(bitmap.pixelsWide, 100)
        XCTAssertEqual(bitmap.pixelsHigh, 100)
        XCTAssertEqual(bitmap.size.width, 50, accuracy: 0.5)
        for x in [5, 50, 94] {
            let color = try XCTUnwrap(bitmap.colorAt(x: x, y: 50)?.usingColorSpace(.sRGB))
            XCTAssertGreaterThan(color.greenComponent, 0.8, "x \(x)")
            XCTAssertLessThan(color.redComponent, 0.3, "x \(x)")
        }
    }

    func testFrostingLightensTheImage() throws {
        let size = CGSize(width: 50, height: 50)
        let plain = try FinderBackgroundPicture.render(stripes(), filling: size, scale: 1, frosted: false)
        let frosted = try FinderBackgroundPicture.render(stripes(), filling: size, scale: 1, frosted: true)
        func red(_ picture: Data) throws -> CGFloat {
            try XCTUnwrap(NSBitmapImageRep(data: picture)?.colorAt(x: 25, y: 25)?.usingColorSpace(.sRGB)).redComponent
        }
        XCTAssertGreaterThan(try red(frosted), try red(plain) + 0.2)
    }

    func testOnlyTheIssuedPictureCountsAsMacEase() throws {
        let issued = pictureDirectory.appending(path: "MacEase Background 0123ABCD.jpg")
        func picture(_ path: String) -> [String: Any] {
            [
                "backgroundType": 2,
                "backgroundImageAlias": Data("prefix".utf8)
                    + FinderViewRecords.aliasPath(of: URL(fileURLWithPath: path)) + Data([0, 0x13]),
            ]
        }
        let records = FinderViewRecords(
            try viewStore([
                ("Plain", ["backgroundType": 0]), ("Colored", ["backgroundType": 1]),
                ("Theirs", picture("/Users/me/MacEase Background vacation.jpg")),
                ("Copy", picture("/Users/me/MacEase Background 0123ABCD.jpg")), ("Ours", picture(issued.path)),
                ("Longer", picture(issued.path + ".png")),
            ]))
        func background(_ name: String, issued: [URL]) throws -> FinderFolderBackground {
            try records.background(ofFolderNamed: name, issued: issued)
        }
        XCTAssertEqual(try background("Plain", issued: []), .standard)
        XCTAssertEqual(try background("Unlisted", issued: []), .standard)
        for name in ["Colored", "theirs", "Copy", "Longer"] {
            XCTAssertEqual(try background(name, issued: [issued]), .other, name)
        }
        XCTAssertEqual(try background("Ours", issued: [pictureDirectory, issued]), .macEase)
        XCTAssertEqual(try background("Ours", issued: []), .other)
    }

    func testDamagedRecordsNeverReadAsPlain() throws {
        let store = try viewStore([("Plain", ["backgroundType": 0])])
        for length in [0, 3, 40, store.count / 2] {
            XCTAssertThrowsError(
                try FinderViewRecords(store.prefix(length)).background(ofFolderNamed: "Plain", issued: []),
                "\(length) bytes")
        }
    }

    func testAddingSkipsFoldersWithBackgroundsAndAppliesTheRest() async throws {
        let folders = try ["A", "B", "Theirs"].map(makeFolder)
        try viewStore([("Theirs", ["backgroundType": 1])]).write(to: root.appending(path: ".DS_Store"))
        var applied: [URL] = []
        let store = makeStore { _, folder in applied.append(folder) }
        await store.chooseImage(try imageFile())
        await store.add(folders)
        XCTAssertEqual(applied.map(\.lastPathComponent), ["A", "B"])
        XCTAssertEqual(store.folders.map(\.url.lastPathComponent), ["A", "B"])
        XCTAssertTrue(try XCTUnwrap(store.failure).contains("Theirs"))
        XCTAssertEqual(makeStore { _, _ in }.folders, store.folders)
    }

    func testBackgroundSavedLateByFinderIsNeverReplaced() async throws {
        let folders = try ["A", "Late"].map(makeFolder)
        let record = try viewStore([("Late", ["backgroundType": 2, "backgroundImageAlias": Data("x".utf8)])])
        let location = root.appending(path: ".DS_Store")
        var waits = 0
        var applied: [String] = []
        let store = makeStore(
            waiting: {
                waits += 1
                if waits == 10 { try record.write(to: location) }
            }, apply: { _, folder in applied.append(folder.lastPathComponent) })
        await store.chooseImage(try imageFile())
        await store.add(folders)
        XCTAssertEqual(waits, 10)
        XCTAssertEqual(applied, ["A"])
        XCTAssertEqual(store.folders.map(\.url.lastPathComponent), ["A"])
        XCTAssertTrue(try XCTUnwrap(store.failure).contains("Late"))
        await store.add([folders[1]])
        XCTAssertEqual(waits, 10, "A known background needs no wait")
        XCTAssertFalse(store.checking)
    }

    func testFoldersOpenAtAnyPointOfTheWaitAreRefused() async throws {
        let folders = try ["First", "Later", "Closed"].map(makeFolder)
        var waits = 0
        var applied: [String] = []
        let store = makeStore(
            waiting: { waits += 1 },
            showing: { waits == 0 ? [folders[0]] : waits == 7 ? [folders[1]] : [] },
            apply: { _, folder in applied.append(folder.lastPathComponent) })
        await store.chooseImage(try imageFile())
        await store.add(folders)
        XCTAssertEqual(applied, ["Closed"])
        let failure = try XCTUnwrap(store.failure)
        for name in ["First", "Later"] {
            XCTAssertTrue(failure.contains(FinderBackgroundStore.Refusal.folderOpen.describe(name)), name)
        }
    }

    func testWindowCropKeepsItsSizeForFoldersAddedLater() async throws {
        var front: CGSize? = CGSize(width: 320, height: 200)
        let store = makeStore(measuring: { front }, apply: { _, _ in })
        await store.chooseImage(try imageFile())
        await store.setPictureSize(.window)
        await store.add([try makeFolder("A")])
        // Adding a folder needs its window closed.
        front = nil
        await store.add([try makeFolder("B")])
        func proportions() throws -> [Double] {
            try store.folders.map { folder in
                let picture = try Data(contentsOf: pictureDirectory.appending(path: folder.pictureName))
                let bitmap = try XCTUnwrap(NSBitmapImageRep(data: picture))
                return Double(bitmap.pixelsWide) / Double(bitmap.pixelsHigh)
            }
        }
        XCTAssertEqual(try proportions(), [1.6, 1.6])
        front = CGSize(width: 400, height: 400)
        await store.setFrosted(true)
        XCTAssertEqual(try proportions(), [1.6, 1.6])
        await store.chooseImage(try imageFile())
        XCTAssertEqual(try proportions(), [1, 1])
    }

    func testUnknownWindowsRefuseBeforeWaiting() async throws {
        let store = makeStore(
            waiting: { XCTFail("Waited for a refused folder") },
            showing: { throw FinderBackgroundScript.Failure.windowsUnknown },
            apply: { _, _ in XCTFail("Finder was asked to change the folder") })
        await store.chooseImage(try imageFile())
        await store.add([try makeFolder("A")])
        XCTAssertEqual(store.failure, FinderBackgroundStore.Refusal.windowsUnknown.describe("A"))
    }

    func testInterruptedWaitChangesNothing() async throws {
        let store = makeStore(
            waiting: { throw CancellationError() }, apply: { _, _ in XCTFail("Finder was asked to change the folder") })
        await store.chooseImage(try imageFile())
        await store.add([try makeFolder("A")])
        XCTAssertTrue(store.folders.isEmpty)
        XCTAssertEqual(try pictures(), [])
        XCTAssertFalse(store.checking)
    }

    func testUnreadableViewRecordsBlockTheFolder() async throws {
        let folder = try makeFolder("A")
        try Data("damaged".utf8).write(to: root.appending(path: ".DS_Store"))
        let store = makeStore { _, _ in XCTFail("Finder was asked to change the folder") }
        await store.chooseImage(try imageFile())
        await store.add([folder])
        XCTAssertTrue(store.folders.isEmpty)
        XCTAssertNotNil(store.failure)
    }

    func testCustomFinderDefaultBlocksEveryFolder() async throws {
        let folder = try makeFolder("A")
        let store = makeStore(plainDefault: false) { _, _ in XCTFail("Finder was asked to change the folder") }
        await store.chooseImage(try imageFile())
        await store.add([folder])
        XCTAssertTrue(store.folders.isEmpty)
    }

    func testRejectedFolderLeavesNoPicture() async throws {
        let store = makeStore { _, _ in throw FinderBackgroundScript.Failure.folderOpen }
        await store.chooseImage(try imageFile())
        await store.add([try makeFolder("A")])
        XCTAssertTrue(store.folders.isEmpty)
        XCTAssertEqual(try pictures(), [])
    }

    func testRemovingOneFolderKeepsTheOthersAndTheOriginal() async throws {
        let original = try imageFile()
        let bytes = try Data(contentsOf: original)
        let store = makeStore { _, _ in }
        await store.chooseImage(original)
        await store.add([try makeFolder("A"), try makeFolder("B")])
        let kept = try XCTUnwrap(store.folders.last)
        await store.remove(store.folders[0])
        XCTAssertEqual(store.folders, [kept])
        XCTAssertEqual(try pictures(), [kept.pictureName])
        XCTAssertEqual(try Data(contentsOf: original), bytes)
    }

    func testRemovedFolderCanBeAddedAgainOnlyWithItsOwnRecord() async throws {
        let folder = try makeFolder("A")
        let store = makeStore { _, _ in }
        await store.chooseImage(try imageFile())
        await store.add([folder])
        let picture = pictureDirectory.appending(path: try XCTUnwrap(store.folders.first).pictureName)
        await store.remove(store.folders[0])
        func record(_ picture: URL) throws {
            let options: [String: Any] = [
                "backgroundType": 2, "backgroundImageAlias": FinderViewRecords.aliasPath(of: picture),
            ]
            try viewStore([("A", options)]).write(to: root.appending(path: ".DS_Store"))
        }
        try record(root.appending(path: "holiday.jpg"))
        await store.add([folder])
        XCTAssertTrue(store.folders.isEmpty)
        try record(picture)
        await store.add([folder])
        XCTAssertEqual(store.folders.map(\.url.lastPathComponent), ["A"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: picture.path), "A moved folder would show it again")
        // Finder may keep naming the first picture.
        await store.remove(store.folders[0])
        await store.add([folder])
        XCTAssertEqual(store.folders.count, 1)
        XCTAssertNil(store.failure)
    }

    func testRemovingEverythingDeletesOnlyMacEaseCopies() async throws {
        let original = try imageFile()
        let store = makeStore { _, _ in }
        await store.chooseImage(original)
        await store.add([try makeFolder("A")])
        let unrelated = pictureDirectory.appending(path: "MacEase Background DEADBEEF.jpg")
        try Data("keep".utf8).write(to: unrelated)
        await store.removeAll()
        XCTAssertFalse(store.hasImage)
        XCTAssertTrue(store.folders.isEmpty)
        XCTAssertEqual(
            try FileManager.default.contentsOfDirectory(atPath: pictureDirectory.path), [unrelated.lastPathComponent])
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
    }

    func testDamagedSettingsNeverReachOtherFiles() async throws {
        let outside = root.appending(path: "Support/keep.jpg")
        try FileManager.default.createDirectory(at: pictureDirectory, withIntermediateDirectories: true)
        try Data("keep".utf8).write(to: outside)
        let unlisted = pictureDirectory.appending(path: "MacEase Background 0123ABCD.jpg")
        try Data("keep".utf8).write(to: unlisted)
        for name in ["../keep.jpg", "MacEase Background 0123ABCD.jpg/../../keep.jpg", "."] {
            let saved: [String: Any] = [
                "folders": [["url": root.absoluteString, "pictureName": name]], "removed": [[String: Any]](),
                "frosted": false, "size": "screen",
            ]
            defaults.set(
                try JSONSerialization.data(withJSONObject: saved), forKey: FinderBackgroundStore.defaultsKey)
            let store = makeStore { _, _ in XCTFail("Finder was asked to change the folder") }
            XCTAssertTrue(store.isDamaged, name)
            XCTAssertTrue(store.folders.isEmpty, name)
            await store.chooseImage(try imageFile())
            XCTAssertFalse(store.hasImage, name)
            await store.removeAll()
            XCTAssertTrue(store.isDamaged, name)
            store.startOver()
            XCTAssertFalse(store.isDamaged, name)
            XCTAssertEqual(try Data(contentsOf: outside), Data("keep".utf8), name)
            XCTAssertEqual(try Data(contentsOf: unlisted), Data("keep".utf8), name)
        }
    }

    func testFailedUpdateKeepsEveryPreviousFile() async throws {
        let store = makeStore { _, _ in }
        await store.chooseImage(try imageFile())
        await store.add([try makeFolder("A"), try makeFolder("B")])
        let names = store.folders.map(\.pictureName)
        let first = pictureDirectory.appending(path: names[0])
        let source = pictureDirectory.appending(path: "Source Image")
        let before = try [first, source].map { try Data(contentsOf: $0) }
        let second = pictureDirectory.appending(path: names[1])
        try FileManager.default.removeItem(at: second)
        try FileManager.default.createDirectory(at: second, withIntermediateDirectories: false)
        await store.setFrosted(true)
        XCTAssertNotNil(store.failure)
        XCTAssertFalse(store.frosted)
        XCTAssertEqual(try [first, source].map { try Data(contentsOf: $0) }, before)
        await store.remove(store.folders[1])
        XCTAssertEqual(store.folders.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    func testFailedWriteRestoresFilesAndRemovesRecreatedOnes() async throws {
        let store = makeStore { _, _ in }
        await store.chooseImage(try imageFile())
        await store.add(try ["A", "B", "C"].map(makeFolder))
        let pictures = store.folders.map { pictureDirectory.appending(path: $0.pictureName) }
        let before = try Data(contentsOf: pictures[0])
        try FileManager.default.removeItem(at: pictures[1])
        try lock(pictures[2], true)
        await store.setFrosted(true)
        XCTAssertNotNil(store.failure)
        XCTAssertFalse(store.frosted)
        XCTAssertEqual(try Data(contentsOf: pictures[0]), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: pictures[1].path))
        XCTAssertEqual(try leftovers(), [])
        try lock(pictures[2], false)
        await store.setFrosted(true)
        XCTAssertTrue(store.frosted)
        XCTAssertEqual(try self.pictures().count, 3)
    }

    func testFailedRemovalKeepsEveryBackground() async throws {
        let store = makeStore { _, _ in }
        await store.chooseImage(try imageFile())
        await store.add(try ["A", "B"].map(makeFolder))
        let folders = store.folders
        let source = pictureDirectory.appending(path: FinderBackgroundFiles.sourceName)
        try lock(source, true)
        await store.removeAll()
        XCTAssertNotNil(store.failure)
        XCTAssertEqual(store.folders, folders)
        XCTAssertTrue(store.hasImage)
        XCTAssertEqual(Set(try pictures()), Set(folders.map(\.pictureName)))
        XCTAssertEqual(makeStore { _, _ in }.folders, folders)
        try lock(source, false)
        await store.removeAll()
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: pictureDirectory.path), [])
    }

    func testInterruptedChangeSettlesOnTheSavedState() async throws {
        let store = makeStore { _, _ in }
        await store.chooseImage(try imageFile())
        await store.add([try makeFolder("A")])
        let name = try XCTUnwrap(store.folders.first).pictureName
        let files = FinderBackgroundFiles(directory: pictureDirectory)
        let before = try Data(contentsOf: files.file(name))
        for committed in [false, true] {
            let created = FinderBackgroundFiles.newPictureName()
            var change = FinderBackgroundFiles.Change(id: UUID(), names: [name, created])
            try files.apply([name, created].map { .init(name: $0, content: Data("new".utf8)) }, as: change)
            change.committed = committed
            try saveInterrupted(change)
            _ = makeStore { _, _ in }
            XCTAssertEqual(try Data(contentsOf: files.file(name)), committed ? Data("new".utf8) : before)
            XCTAssertEqual(FileManager.default.fileExists(atPath: try files.file(created).path), committed)
            XCTAssertEqual(try leftovers(), [])
        }
    }

    func testInterruptedCleanupKeepsRestoredPictures() throws {
        let files = FinderBackgroundFiles(directory: pictureDirectory)
        let names = [FinderBackgroundFiles.newPictureName(), FinderBackgroundFiles.newPictureName()]
        let pictures = try names.map(files.file)
        try FileManager.default.createDirectory(at: pictureDirectory, withIntermediateDirectories: true)
        for picture in pictures { try Data("old".utf8).write(to: picture) }
        let change = FinderBackgroundFiles.Change(id: UUID(), names: names)
        try files.apply(names.map { .init(name: $0, content: Data("new".utf8)) }, as: change)
        try lock(pictureDirectory.appending(path: "Change \(change.id.uuidString)/\(names[1])"), true)
        XCTAssertThrowsError(try files.rollBack(change))
        let blocked = try XCTUnwrap(
            FileManager.default.enumerator(at: pictureDirectory, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }
                .first {
                    $0.lastPathComponent == names[1]
                        && $0.pathComponents.contains { $0.hasSuffix(change.id.uuidString) }
                })
        try lock(blocked, false)
        try files.rollBack(change)
        for picture in pictures { XCTAssertEqual(try Data(contentsOf: picture), Data("old".utf8)) }
        XCTAssertEqual(try leftovers(), [])
    }

    func testInterruptedBackupLeavesPicturesAlone() throws {
        let files = FinderBackgroundFiles(directory: pictureDirectory)
        let change = FinderBackgroundFiles.Change(id: UUID(), names: [FinderBackgroundFiles.newPictureName()])
        let partial = pictureDirectory.appending(path: "Preparing \(change.id.uuidString)")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        let picture = try files.file(change.names[0])
        try Data("old".utf8).write(to: picture)
        try files.rollBack(change)
        XCTAssertEqual(try Data(contentsOf: picture), Data("old".utf8))
        XCTAssertEqual(try leftovers(), [])
    }

    func testChangingTheEffectUpdatesPicturesWithoutFinder() async throws {
        var requests = 0
        let store = makeStore { _, _ in requests += 1 }
        await store.chooseImage(try imageFile())
        await store.add([try makeFolder("A")])
        let picture = pictureDirectory.appending(path: try XCTUnwrap(store.folders.first).pictureName)
        let before = try Data(contentsOf: picture)
        await store.setFrosted(true)
        XCTAssertTrue(store.frosted)
        XCTAssertNotEqual(try Data(contentsOf: picture), before)
        XCTAssertEqual(requests, 1)
    }

    private var pictureDirectory: URL { root.appending(path: "Support/Finder Backgrounds") }

    private func pictures() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: pictureDirectory.path)
            .filter(FinderBackgroundFiles.isPictureName)
    }

    private func leftovers() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: pictureDirectory.path)
            .filter { !FinderBackgroundFiles.isManagedName($0) }
    }

    private func lock(_ file: URL, _ locked: Bool) throws {
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: file.path)
    }

    private func saveInterrupted(_ change: FinderBackgroundFiles.Change) throws {
        let stored = try XCTUnwrap(defaults.data(forKey: FinderBackgroundStore.defaultsKey))
        var saved = try XCTUnwrap(JSONSerialization.jsonObject(with: stored) as? [String: Any])
        saved["change"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(change))
        defaults.set(try JSONSerialization.data(withJSONObject: saved), forKey: FinderBackgroundStore.defaultsKey)
    }

    private func makeStore(
        plainDefault: Bool = true, waiting: @escaping () async throws -> Void = {},
        showing: @escaping () async throws -> [URL] = { [] },
        measuring: @escaping () async throws -> CGSize? = { nil },
        apply: @escaping (URL, URL) async throws -> Void
    ) -> FinderBackgroundStore {
        FinderBackgroundStore(
            defaults: defaults, supportDirectory: root.appending(path: "Support"), applyInFinder: apply,
            frontContentSize: measuring,
            finderDefaultIsPlain: { plainDefault }, openFolders: showing,
            waitOneSecond: waiting)
    }

    private func makeFolder(_ name: String) throws -> URL {
        let folder = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    private func imageFile() throws -> URL {
        let file = root.appending(path: "original.png")
        try stripes().write(to: file)
        return file
    }

    // Red, green and blue vertical thirds.
    private func stripes() throws -> Data {
        let canvas = try XCTUnwrap(
            CGContext(
                data: nil, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                space: try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB)),
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        for (index, color) in [(1, 0, 0), (0, 1, 0), (0, 0, 1)].enumerated() {
            canvas.setFillColor(red: CGFloat(color.0), green: CGFloat(color.1), blue: CGFloat(color.2), alpha: 1)
            canvas.fill(CGRect(x: index * 100, y: 0, width: 100, height: 100))
        }
        let output = NSMutableData()
        let writer = try XCTUnwrap(
            CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, try XCTUnwrap(canvas.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        return output as Data
    }

    // A single-leaf store in Finder's buddy layout.
    private func viewStore(_ records: [(name: String, options: [String: Any])]) throws -> Data {
        func word(_ value: Int) -> Data { withUnsafeBytes(of: UInt32(value).bigEndian) { Data($0) } }
        var leaf = word(0) + word(records.count)
        for record in records {
            let name = try XCTUnwrap(record.name.data(using: .utf16BigEndian))
            let options = try PropertyListSerialization.data(
                fromPropertyList: record.options, format: .binary, options: 0)
            leaf += word(name.count / 2) + name + Data("icvpblob".utf8) + word(options.count) + options
        }
        let headerBlock = 64
        let leafBlock = 128
        let leafBits = 12
        let rootOffset = leafBlock + 1 << leafBits
        var root = word(3) + word(0) + word(rootOffset | 11) + word(headerBlock | 5) + word(leafBlock | leafBits)
        root += Data(count: 4 * 253) + word(1) + Data([4]) + Data("DSDB".utf8) + word(1)
        var store = word(1) + Data("Bud1".utf8) + word(rootOffset) + word(root.count) + word(rootOffset)
        store += Data(count: headerBlock + 4 - store.count) + word(2)
        store += Data(count: leafBlock + 4 - store.count) + leaf
        store += Data(count: rootOffset + 4 - store.count) + root
        return store
    }
}
