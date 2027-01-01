import Foundation

/// Touches only files named in changes.
struct FinderBackgroundFiles: Sendable {
    enum Failure: Error { case unmanaged }

    /// Saved before any file changes.
    struct Change: Codable, Equatable {
        let id: UUID
        let names: [String]
        var committed = false
    }

    struct Output: Sendable {
        let name: String
        /// Nil deletes the file.
        let content: Data?
    }

    static let sourceName = "Source Image"

    let directory: URL

    static func newPictureName() -> String {
        "MacEase Background \(UUID().uuidString.prefix(8)).jpg"
    }

    static func isPictureName(_ name: String) -> Bool {
        name.wholeMatch(of: /MacEase Background [0-9A-F]{8}\.jpg/) != nil
    }

    static func isManagedName(_ name: String) -> Bool {
        name == sourceName || isPictureName(name)
    }

    func file(_ name: String) throws -> URL {
        guard Self.isManagedName(name) else { throw Failure.unmanaged }
        return directory.appending(path: name)
    }

    /// After a failure, call `rollBack`.
    func apply(_ outputs: [Output], as change: Change) throws {
        if try !isDirectory(directory) {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let preparing = preparing(change)
        try FileManager.default.createDirectory(at: preparing, withIntermediateDirectories: false)
        for name in change.names {
            let current = try file(name)
            guard try isRegularFile(current) else { continue }
            try Data(contentsOf: current).write(to: preparing.appending(path: name))
        }
        // The rename marks the backups as complete.
        try FileManager.default.moveItem(at: preparing, to: backups(change))
        for output in outputs {
            let destination = try file(output.name)
            if let content = output.content {
                try content.write(to: destination, options: .atomic)
            } else {
                try remove(destination)
            }
        }
    }

    func rollBack(_ change: Change) throws {
        let backups = backups(change)
        if try isDirectory(backups) {
            for name in change.names {
                let destination = try file(name)
                let backup = backups.appending(path: name)
                if try isRegularFile(backup) {
                    let previous = try Data(contentsOf: backup)
                    if try isRegularFile(destination), try Data(contentsOf: destination) == previous { continue }
                    try previous.write(to: destination, options: .atomic)
                } else {
                    try remove(destination)
                }
            }
            // A missing backup must never follow cleanup.
            try FileManager.default.moveItem(at: backups, to: preparing(change))
        }
        try finish(change)
    }

    func finish(_ change: Change) throws {
        for folder in [preparing(change), backups(change)] where try isDirectory(folder) {
            for name in change.names {
                guard Self.isManagedName(name) else { throw Failure.unmanaged }
                try remove(folder.appending(path: name))
            }
            // Keeps anything MacEase did not write.
            if try FileManager.default.contentsOfDirectory(atPath: folder.path).isEmpty {
                try FileManager.default.removeItem(at: folder)
            }
        }
    }

    private func preparing(_ change: Change) -> URL {
        directory.appending(path: "Preparing \(change.id.uuidString)")
    }

    private func backups(_ change: Change) -> URL {
        directory.appending(path: "Change \(change.id.uuidString)")
    }

    private func remove(_ file: URL) throws {
        if try isRegularFile(file) { try FileManager.default.removeItem(at: file) }
    }

    // Links and folders are never ours.
    private func isRegularFile(_ file: URL) throws -> Bool {
        try exists(file, as: .typeRegular)
    }

    private func isDirectory(_ folder: URL) throws -> Bool {
        try exists(folder, as: .typeDirectory)
    }

    private func exists(_ url: URL, as expected: FileAttributeType) throws -> Bool {
        do {
            let type = try FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
            guard type == expected else { throw Failure.unmanaged }
            return true
        } catch CocoaError.fileReadNoSuchFile {
            return false
        }
    }
}
