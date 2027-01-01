import AppKit
import Engine
import Observation
import os

@MainActor
@Observable
final class FinderBackgroundStore {
    enum PictureSize: String, Codable {
        case screen, window
    }

    struct Folder: Codable, Equatable, Identifiable {
        let url: URL
        let pictureName: String

        var id: URL { url }
    }

    enum Refusal: Error, Equatable {
        case folderOpen, windowsUnknown, existingBackground, unreadable, unsupported, automationDenied, failed

        func describe(_ folder: String) -> String {
            switch self {
            case .folderOpen:
                String(localized: "“\(folder)” is open in Finder. Close its windows and tabs, then add it again.")
            case .windowsUnknown:
                String(
                    localized:
                        "MacEase couldn’t check your open Finder windows. Close them, then add “\(folder)” again."
                )
            case .existingBackground:
                String(localized: "“\(folder)” already has a background set in Finder. MacEase left it unchanged.")
            case .unreadable:
                String(
                    localized:
                        "MacEase couldn’t check whether “\(folder)” already has a background, so it left it unchanged."
                )
            case .unsupported:
                String(localized: "MacEase can’t set a background for “\(folder)”. Choose a regular folder.")
            case .automationDenied:
                String(localized: "Allow MacEase to control Finder in Privacy & Security → Automation.")
            case .failed:
                String(localized: "Finder couldn’t set the background for “\(folder)”.")
            }
        }
    }

    private struct Saved: Codable {
        var folders: [Folder] = []
        // Finder keeps pointing at removed pictures.
        var removed: [Folder] = []
        var frosted = false
        var size = PictureSize.screen
        // Folders are added with their windows closed.
        var windowSize: CGSize?
        var change: FinderBackgroundFiles.Change?
    }

    private enum SavedFailure: Error { case invalid }

    static let defaultsKey = "finderBackground"
    // Finder took five seconds in measurements.
    private static let finderSaveSeconds = 10
    // Two stores would overwrite each other's changes.
    static let shared = FinderBackgroundStore()

    private(set) var preview: NSImage?
    private(set) var busy = false
    private(set) var checking = false
    /// Without history, no file is known ours.
    private(set) var isDamaged = false
    private(set) var failure: String?
    private var saved = Saved()

    private let defaults: UserDefaults
    private let files: FinderBackgroundFiles
    private let applyInFinder: (URL, URL) async throws -> Void
    private let requestAccess: () async throws -> Void
    private let frontContentSize: () async throws -> CGSize?
    private let finderDefaultIsPlain: () -> Bool
    private let openFolders: () async throws -> [URL]
    private let waitOneSecond: () async throws -> Void
    private let logger = Logger(category: "finder-background")

    private convenience init() {
        let script = FinderBackgroundScript()
        self.init(
            defaults: .standard, supportDirectory: HostConfiguration.current.supportDirectory,
            applyInFinder: { try await script.apply($0, to: $1) },
            requestAccess: { try await script.requestAccess() },
            frontContentSize: { try await script.frontContentSize() },
            finderDefaultIsPlain: Self.finderDefaultIsPlain,
            openFolders: { try await script.openFolders() },
            waitOneSecond: { try await Task.sleep(for: .seconds(1)) })
    }

    init(
        defaults: UserDefaults, supportDirectory: URL,
        applyInFinder: @escaping (URL, URL) async throws -> Void,
        requestAccess: @escaping () async throws -> Void = {},
        frontContentSize: @escaping () async throws -> CGSize? = { nil },
        finderDefaultIsPlain: @escaping () -> Bool = { true },
        openFolders: @escaping () async throws -> [URL] = { [] },
        waitOneSecond: @escaping () async throws -> Void = {}
    ) {
        self.defaults = defaults
        files = FinderBackgroundFiles(
            directory: supportDirectory.appending(path: "Finder Backgrounds", directoryHint: .isDirectory))
        self.applyInFinder = applyInFinder
        self.requestAccess = requestAccess
        self.frontContentSize = frontContentSize
        self.finderDefaultIsPlain = finderDefaultIsPlain
        self.openFolders = openFolders
        self.waitOneSecond = waitOneSecond
        do {
            saved = try Self.load(from: defaults)
        } catch {
            logger.error("Saved Finder backgrounds are unusable: \(String(describing: error))")
            isDamaged = true
            failure = String(
                localized:
                    "The saved folder backgrounds can’t be read. Start over to set them up again. Images already shown in Finder stay there."
            )
        }
        do {
            try settle()
        } catch {
            report(error)
        }
        do {
            preview = NSImage(contentsOf: try files.file(FinderBackgroundFiles.sourceName))
        } catch {
            report(error)
        }
    }

    var folders: [Folder] { saved.folders }
    var frosted: Bool { saved.frosted }
    var size: PictureSize { saved.size }
    var hasImage: Bool { preview != nil }

    func chooseImage(_ url: URL) async {
        await perform {
            let image = try await Self.offMain { try Data(contentsOf: url) }
            try await self.update(
                image, replacingSource: true, frosted: self.frosted, size: self.size, measuring: true)
            self.preview = NSImage(data: image)
        }
    }

    func setFrosted(_ frosted: Bool) async {
        await change(frosted: frosted, size: size, measuring: false)
    }

    func setPictureSize(_ size: PictureSize) async {
        await change(frosted: frosted, size: size, measuring: true)
    }

    func add(_ urls: [URL]) async {
        await perform {
            try await self.requestAccess()
            let picture = try await self.render(
                try await self.sourceImage(), frosted: self.frosted, size: self.size,
                windowSize: self.saved.windowSize)
            let added = Set(self.folders.map(\.url.path))
            var problems: [String] = []
            var allowed = await self.accepted(
                urls.map(\.standardizedFileURL).filter { !added.contains($0.path) }, problems: &problems
            ) { try await self.checkBackground(of: $0) }
            // Finder saves recent backgrounds late.
            self.checking = true
            defer { self.checking = false }
            allowed = await self.closed(allowed, problems: &problems)
            for _ in 0..<Self.finderSaveSeconds where !allowed.isEmpty {
                try await self.waitOneSecond()
                allowed = await self.closed(allowed, problems: &problems)
            }
            _ = await self.accepted(allowed, problems: &problems) { try await self.add($0, picture: picture) }
            if !problems.isEmpty { self.failure = problems.joined(separator: "\n") }
        }
    }

    // Folders open now may change before applying.
    private func closed(_ urls: [URL], problems: inout [String]) async -> [URL] {
        guard !urls.isEmpty else { return [] }
        let shown: Result<Set<String>, any Error>
        do {
            shown = .success(Set(try await openFolders().map(Self.resolvedPath)))
        } catch {
            shown = .failure(error)
        }
        return await accepted(urls, problems: &problems) { url in
            if try shown.get().contains(Self.resolvedPath(url)) { throw Refusal.folderOpen }
        }
    }

    private static func resolvedPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().path
    }

    private func accepted(
        _ urls: [URL], problems: inout [String], by step: (URL) async throws -> Void
    ) async -> [URL] {
        var accepted: [URL] = []
        for url in urls {
            do {
                try await step(url)
                accepted.append(url)
            } catch {
                logger.error("Finder background refused: \(String(describing: error))")
                problems.append(Self.refusal(error).describe(url.lastPathComponent))
            }
        }
        return accepted
    }

    /// Finder shows its default without the picture.
    func remove(_ folder: Folder) async {
        await perform { try await self.retire(folder) }
    }

    /// Also deletes MacEase's copy of the image.
    func removeAll() async {
        await perform {
            var next = self.saved
            next.removed += next.folders
            next.folders = []
            let names = self.folders.map(\.pictureName) + [FinderBackgroundFiles.sourceName]
            try await self.commit(names.map { .init(name: $0, content: nil) }, saving: next)
            self.preview = nil
        }
    }

    /// Forgets unreadable settings and deletes nothing.
    func startOver() {
        guard isDamaged else { return }
        do {
            try save(Saved())
            isDamaged = false
            failure = nil
        } catch {
            report(error)
        }
    }

    private func retire(_ folder: Folder) async throws {
        var next = saved
        next.folders.removeAll { $0 == folder }
        next.removed.append(folder)
        try await commit([.init(name: folder.pictureName, content: nil)], saving: next)
    }

    private func checkBackground(of url: URL) async throws {
        guard finderDefaultIsPlain() else { throw Refusal.existingBackground }
        // Finder's record can name an earlier picture.
        let issued = try saved.removed.filter { $0.url.path == url.path }.map { try files.file($0.pictureName) }
        let background = try await Self.offMain {
            guard Self.isSupported(url) else { throw Refusal.unsupported }
            do {
                return try FinderFolderBackground.read(of: url, issued: issued)
            } catch {
                throw Refusal.unreadable
            }
        }
        guard background != .other else { throw Refusal.existingBackground }
    }

    private func add(_ url: URL, picture: Data) async throws {
        try await checkBackground(of: url)
        // Reused names could revive a moved folder.
        let folder = Folder(url: url, pictureName: FinderBackgroundFiles.newPictureName())
        var next = saved
        next.folders.append(folder)
        // Saved first so a crash stays removable.
        try await commit([.init(name: folder.pictureName, content: picture)], saving: next)
        do {
            try await applyInFinder(try files.file(folder.pictureName), url)
        } catch {
            try await retire(folder)
            throw error
        }
    }

    private func change(frosted: Bool, size: PictureSize, measuring: Bool) async {
        await perform {
            if self.hasImage {
                if measuring, size == .window { try await self.requestAccess() }
                try await self.update(
                    try await self.sourceImage(), replacingSource: false, frosted: frosted, size: size,
                    measuring: measuring)
            } else {
                var next = self.saved
                next.frosted = frosted
                next.size = size
                try self.save(next)
            }
        }
    }

    // Finder follows replaced files at their path.
    private func update(
        _ image: Data, replacingSource: Bool, frosted: Bool, size: PictureSize, measuring: Bool
    ) async throws {
        let measured = measuring && size == .window ? try await frontContentSize() : nil
        let windowSize = measured ?? saved.windowSize
        let picture = try await render(image, frosted: frosted, size: size, windowSize: windowSize)
        var outputs = folders.map { FinderBackgroundFiles.Output(name: $0.pictureName, content: picture) }
        if replacingSource { outputs.append(.init(name: FinderBackgroundFiles.sourceName, content: image)) }
        var next = saved
        next.frosted = frosted
        next.size = size
        next.windowSize = windowSize
        try await commit(outputs, saving: next)
    }

    /// Changes files and settings together.
    private func commit(_ outputs: [FinderBackgroundFiles.Output], saving next: Saved) async throws {
        try settle()
        let change = FinderBackgroundFiles.Change(id: UUID(), names: outputs.map(\.name))
        var started = saved
        started.change = change
        try save(started)
        do {
            try await Self.offMain { [files] in try files.apply(outputs, as: change) }
        } catch {
            try settle()
            throw error
        }
        var committed = next
        committed.change = change
        committed.change?.committed = true
        try save(committed)
        try settle()
    }

    private func settle() throws {
        guard let change = saved.change else { return }
        if change.committed { try files.finish(change) } else { try files.rollBack(change) }
        var settled = saved
        settled.change = nil
        try save(settled)
    }

    private func sourceImage() async throws -> Data {
        let source = try files.file(FinderBackgroundFiles.sourceName)
        return try await Self.offMain { try Data(contentsOf: source) }
    }

    private func render(
        _ image: Data, frosted: Bool, size: PictureSize, windowSize: CGSize?
    ) async throws -> Data {
        let screens = NSScreen.screens
        let screen = CGSize(
            width: screens.map(\.frame.width).max() ?? 0, height: screens.map(\.frame.height).max() ?? 0)
        let scale = screens.map(\.backingScaleFactor).max() ?? 1
        let points = size == .window ? windowSize ?? screen : screen
        return try await Self.offMain {
            try FinderBackgroundPicture.render(image, filling: points, scale: scale, frosted: frosted)
        }
    }

    private func perform(_ work: () async throws -> Void) async {
        guard !busy, !isDamaged else { return }
        busy = true
        defer { busy = false }
        failure = nil
        do {
            try await work()
        } catch {
            report(error)
        }
    }

    private func report(_ error: any Error) {
        logger.error("Finder background change failed: \(String(describing: error))")
        failure =
            if Self.refusal(error) == .automationDenied {
                Refusal.automationDenied.describe("")
            } else {
                String(localized: "The background couldn’t be updated. Choose another image or try again.")
            }
    }

    private func save(_ next: Saved) throws {
        defaults.set(try JSONEncoder().encode(next), forKey: Self.defaultsKey)
        saved = next
    }

    private static func load(from defaults: UserDefaults) throws -> Saved {
        guard let stored = defaults.object(forKey: defaultsKey) else { return Saved() }
        guard let stored = stored as? Data else { throw SavedFailure.invalid }
        let saved = try JSONDecoder().decode(Saved.self, from: stored)
        let all = saved.folders + saved.removed
        guard all.allSatisfy({ $0.url.isFileURL && FinderBackgroundFiles.isPictureName($0.pictureName) }),
            Set(all.map(\.pictureName)).count == all.count,
            saved.change?.names.allSatisfy(FinderBackgroundFiles.isManagedName) ?? true
        else { throw SavedFailure.invalid }
        return saved
    }

    private static func refusal(_ error: any Error) -> Refusal {
        switch error {
        case let refusal as Refusal: refusal
        case FinderBackgroundScript.Failure.folderOpen: .folderOpen
        case FinderBackgroundScript.Failure.windowsUnknown: .windowsUnknown
        case FinderBackgroundScript.Failure.automationDenied: .automationDenied
        default: .failed
        }
    }

    // Volume roots and the desktop differ.
    private nonisolated static func isSupported(_ url: URL) -> Bool {
        guard
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey, .isVolumeKey]),
            values.isDirectory == true, values.isPackage != true, values.isVolume != true,
            url.path != URL.desktopDirectory.standardizedFileURL.path
        else { return false }
        return FileManager.default.isWritableFile(atPath: url.deletingLastPathComponent().path)
    }

    // A picture would hide a custom default.
    private static func finderDefaultIsPlain() -> Bool {
        let finder = "com.apple.finder" as CFString
        CFPreferencesAppSynchronize(finder)
        let standard = CFPreferencesCopyAppValue("StandardViewSettings" as CFString, finder) as? [String: Any]
        let icons = standard?["IconViewSettings"] as? [String: Any]
        return (icons?["backgroundType"] as? Int ?? 0) == 0
    }

    private nonisolated static func offMain<Value: Sendable>(
        _ work: @escaping @Sendable () throws -> Value
    ) async throws -> Value {
        try await Task.detached(priority: .userInitiated, operation: work).value
    }
}
