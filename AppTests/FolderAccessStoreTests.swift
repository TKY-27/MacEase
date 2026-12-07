import XCTest

@testable import MacEase

@MainActor
final class FolderAccessStoreTests: XCTestCase {
    func testDuplicateFolderIdentifiersRemainIndependentlyRemovableAfterReload() throws {
        let defaults = try makeIsolatedDefaults()
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let urls = ["one", "two", "three"].map { root.appending(path: $0) }
        let rows = try zip(["shared", "shared", "desktop"], urls).map { id, url in
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            return ["id": id, "path": url.path, "bookmark": bookmark.base64EncodedString()]
        }
        defaults.set(try JSONEncoder().encode(rows), forKey: "finder.additionalFolders")
        let store = FolderAccessStore(defaults: defaults)
        XCTAssertEqual(Set(store.locations.map(\.id)).count, store.locations.count)
        let added = store.locations.filter(\.removable)
        XCTAssertEqual(
            added.map { $0.url.resolvingSymlinksInPath().path }, urls.map { $0.resolvingSymlinksInPath().path })
        XCTAssertEqual(added.first?.id, "shared")
        store.remove(try XCTUnwrap(added.first))
        let reloaded = FolderAccessStore(defaults: defaults).locations.filter(\.removable)
        XCTAssertEqual(reloaded.map(\.id), Array(added.dropFirst()).map(\.id))
        XCTAssertEqual(
            reloaded.map { $0.url.resolvingSymlinksInPath().path },
            urls.dropFirst().map { $0.resolvingSymlinksInPath().path })
        XCTAssertTrue(reloaded.allSatisfy(\.registrationAvailable))
    }
}
