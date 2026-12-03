import XCTest

extension XCTestCase {
    /// Path-named domain keeps cfprefsd out of ~/Library/Preferences.
    func makeIsolatedDefaults() throws -> UserDefaults {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MacEaseDefaults-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let domain = directory.appending(path: "defaults").path
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        addTeardownBlock {
            UserDefaults.standard.removePersistentDomain(forName: domain)
            try FileManager.default.removeItem(at: directory)
        }
        return defaults
    }
}
