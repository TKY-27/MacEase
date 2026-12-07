import Foundation
import Synchronization
import os

/// Registry lets a crash be cleaned later.
public final class StagingArea: Sendable {
    private struct Paths {
        var live: Set<String> = []
        var retained: Set<String> = []
        var tracked: Set<String> = []
        var registryLoaded = false
    }

    let supportDirectory: URL
    private let registry: URL
    private let paths = Mutex(Paths())
    private let logger = Logger(category: "staging")

    public init(supportDirectory: URL) {
        self.supportDirectory = supportDirectory
        registry = supportDirectory.appending(path: "staging.json")
    }

    func makeDirectory(for original: URL) throws -> URL {
        try paths.withLock { paths in
            try loadRegistry(into: &paths)
            let directory = try FileManager.default.url(
                for: .itemReplacementDirectory,
                in: .userDomainMask,
                appropriateFor: original,
                create: true
            )
            let tracked = paths.tracked.union([directory.path])
            do {
                try persist(tracked)
            } catch {
                if !delete(directory) { paths.tracked.insert(directory.path) }
                throw error
            }
            paths.tracked = tracked
            paths.live.insert(directory.path)
            return directory
        }
    }

    func remove(_ directory: URL) {
        paths.withLock { paths in
            guard paths.tracked.contains(directory.path), !paths.retained.contains(directory.path) else { return }
            if delete(directory) { paths.tracked.remove(directory.path) }
            paths.live.remove(directory.path)
            persistLogging(paths.tracked)
        }
    }

    func retain(_ directory: URL) {
        paths.withLock { paths in _ = paths.retained.insert(directory.path) }
    }

    func release(_ directory: URL) {
        paths.withLock { paths in _ = paths.retained.remove(directory.path) }
        remove(directory)
    }

    /// Removes directories left by a previous run.
    public func removeStale() {
        paths.withLock { paths in
            do {
                try loadRegistry(into: &paths)
            } catch {
                logger.error(
                    "Staging registry unreadable at \(self.registry.path, privacy: .private): \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public): \(error.localizedDescription, privacy: .private)"
                )
                return
            }
            guard !paths.tracked.isEmpty else { return }
            for path in paths.tracked.subtracting(paths.live) {
                let directory = URL(fileURLWithPath: path, isDirectory: true)
                guard Self.isItemReplacementDirectory(directory) else {
                    logger.error("Skipped a registry entry that is not a staging directory")
                    paths.tracked.remove(path)
                    continue
                }
                if delete(directory) { paths.tracked.remove(path) }
            }
            persistLogging(paths.tracked)
        }
    }

    private func loadRegistry(into paths: inout Paths) throws {
        guard !paths.registryLoaded else { return }
        do {
            let stale = try JSONDecoder().decode([String].self, from: Data(contentsOf: registry))
            paths.tracked.formUnion(stale)
        } catch CocoaError.fileReadNoSuchFile {
            paths.registryLoaded = true
            return
        }
        paths.registryLoaded = true
    }

    /// Masked output relies on owner-only staging.
    static func isPrivate(owner: uid_t, mode: mode_t, acl: acl_t?, user: uid_t) -> Bool {
        guard owner == user, mode & 0o077 == 0 else { return false }
        guard let acl else { return true }
        var entry: acl_entry_t?
        var position = ACL_FIRST_ENTRY.rawValue
        while acl_get_entry(acl, position, &entry) == 0 {
            position = ACL_NEXT_ENTRY.rawValue
            var tag = ACL_UNDEFINED_TAG
            // Any grant may reach someone else.
            guard let entry, acl_get_tag_type(entry, &tag) == 0, tag != ACL_EXTENDED_ALLOW else { return false }
        }
        return true
    }

    static func isPrivate(_ directory: URL) throws -> Bool {
        var metadata = stat()
        guard lstat(directory.path, &metadata) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let acl = acl_get_file(directory.path, ACL_TYPE_EXTENDED)
        if acl == nil, errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { if let acl { acl_free(UnsafeMutableRawPointer(acl)) } }
        return isPrivate(owner: metadata.st_uid, mode: metadata.st_mode, acl: acl, user: geteuid())
    }

    static func isItemReplacementDirectory(_ url: URL) -> Bool {
        url.lastPathComponent.hasPrefix("NSIRD_")
            && url.deletingLastPathComponent().lastPathComponent == "TemporaryItems"
    }

    private func delete(_ directory: URL) -> Bool {
        do {
            try FileManager.default.removeItem(at: directory)
            return true
        } catch CocoaError.fileNoSuchFile where !FileManager.default.fileExists(atPath: directory.path) {
            return true
        } catch {
            logger.error(
                "Staging removal failed at \(directory.path, privacy: .private): \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public): \(error.localizedDescription, privacy: .private)"
            )
            return false
        }
    }

    private func persist(_ paths: Set<String>) throws {
        try PrivateFile.write(JSONEncoder().encode(paths.sorted()), to: registry)
    }

    private func persistLogging(_ paths: Set<String>) {
        do {
            try persist(paths)
        } catch {
            logger.error(
                "Staging registry write failed at \(self.registry.path, privacy: .private): \((error as NSError).domain, privacy: .public) \((error as NSError).code, privacy: .public): \(error.localizedDescription, privacy: .private)"
            )
        }
    }
}
