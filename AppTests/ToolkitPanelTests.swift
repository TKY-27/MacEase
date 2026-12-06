import Engine
import MenuCatalog
import XCTest

@testable import MacEase

@MainActor
final class ToolkitPanelTests: XCTestCase {
    func testChangingRelatedFolderClearsPreviousResults() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let other = root.appending(path: "other", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let source = root.appending(path: "source")
        try Data("match".utf8).write(to: source)
        try Data("match".utf8).write(to: root.appending(path: "copy"))
        let model = RelatedFilesModel(source: source)
        model.find()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.matches.count, 1)
        model.find()
        model.folder = other
        XCTAssertTrue(model.matches.isEmpty)
        XCTAssertFalse(model.isSearching)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(model.matches.isEmpty)
        try Data("match".utf8).write(to: other.appending(path: "other-copy"))
        model.find()
        for _ in 0..<100 where model.isSearching { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(model.matches.map { $0.url.lastPathComponent }, ["other-copy"])
        model.close()
    }

    func testRemovedVisibilityMigratesOnceAndPlacementsPersistIndependently() throws {
        let defaults = try makeIsolatedDefaults()
        defaults.set(
            [
                "video.trim/", "image.copyBase64/", "any.sourceInfo/", "image.aiCustom/", "image.convert/png",
                "image.traceSVG/", "files.finish/", "jar.decompile/",
            ],
            forKey: "hiddenMenuEntries")
        defaults.set(["video.trim", "any.sourceInfo"], forKey: "hiddenOperations")
        let store = SettingsStore(defaults: defaults)
        let edit = MenuGroupID(rawValue: "video.edit")
        XCTAssertEqual(store.hiddenEntries, ["image.convert/png"])
        XCTAssertEqual(store.menuScope(.video).section(of: edit), .hidden)
        XCTAssertNil(defaults.object(forKey: "hiddenOperations"))
        var changes = 0
        store.onChange = { changes += 1 }
        let convert = MenuGroupID(rawValue: "image.convert")
        store.rearrangeMenu(.image) { $0.move([convert], to: .more) }
        XCTAssertEqual(changes, 1)
        XCTAssertEqual(store.hiddenEntries, ["image.convert/png"])
        store.rearrangeMenu(.video) { $0.show([edit]) }
        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.menuScope(.video).section(of: edit), .menu)
        XCTAssertEqual(restored.menuScope(.image).section(of: convert), .more)
        restored.resetAll()
        XCTAssertFalse(restored.menuArrangement.isCustomized(.image))
        XCTAssertFalse(SettingsStore(defaults: defaults).menuArrangement.isCustomized(.image))
    }

    func testLegacyHiddenTrimMigratesToEditing() throws {
        let defaults = try makeIsolatedDefaults()
        defaults.set(
            ["video.trim", "image.copyBase64", "video.aiCustom", "audio.aiCustom"], forKey: "hiddenOperations")
        let store = SettingsStore(defaults: defaults)
        XCTAssertEqual(store.hiddenEntries, [])
        XCTAssertEqual(store.menuScope(.video).section(of: MenuGroupID(rawValue: "video.edit")), .hidden)
        XCTAssertNil(defaults.object(forKey: "hiddenOperations"))
    }

    func testGalleryModeClearsMediaOptionsAndPendingSelection() async {
        let model = MediaDownloadModel(destination: URL(filePath: "/tmp"))
        model.resolution = 1080
        model.selectedIDs = ["previous-video"]
        model.images = true
        XCTAssertNil(model.resolution)
        XCTAssertNil(model.subtitle)
        XCTAssertTrue(model.selectedIDs.isEmpty)
        XCTAssertFalse(model.canDownload)
        XCTAssertEqual(MediaDownloadKind.images.formats, [.source])
        await model.close()
    }

    func testProtectionClearsSecretsWhenDismissed() {
        let model = FileProtectionModel(source: URL(filePath: "/tmp/example.age")) { _ in
            XCTFail("Closing a panel must not submit a job")
        }
        XCTAssertTrue(model.decrypt)
        model.password = "test-only passphrase"
        model.confirmation = "test-only passphrase"
        XCTAssertTrue(model.canRun)
        model.close()
        XCTAssertTrue(model.password.isEmpty)
        XCTAssertTrue(model.confirmation.isEmpty)
        XCTAssertFalse(model.canRun)
    }
}
