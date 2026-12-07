import Foundation

/// Keeps test trashing off the user's Trash.
enum TestVolume {
    private static let volume: TestDiskImage = {
        do { return try TestDiskImage() } catch { fatalError("Test volume setup failed: \(error)") }
    }()

    static var root: URL { volume.mount }

    static func makeFolder() throws -> URL {
        try TestTemporaryFolders.makeFolder(in: root)
    }
}
