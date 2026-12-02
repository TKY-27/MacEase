import AppKit
import Darwin
import Engine
import MenuCatalog

@MainActor
final class FinderCommands {
    enum Failure: LocalizedError, Equatable {
        case invalidSelection, invalidFolder, invalidTemplate
        case pasteboardWrite
        case missingTerminal(URL)
        case itemFailed(EngineError, file: String)

        var errorDescription: String? {
            switch self {
            case .invalidSelection: String(localized: "Select a file or folder and try again.")
            case .invalidFolder: String(localized: "Choose an existing folder and try again.")
            case .invalidTemplate:
                String(
                    localized:
                        "This New File template is no longer enabled. Enable it in Settings > Finder Menu > Commands > New File > Options."
                )
            case .pasteboardWrite: String(localized: "The clipboard could not be updated. Try again.")
            case .missingTerminal(let application):
                String(
                    localized:
                        "The terminal application at \(application.path) isn’t available. Choose another application in Settings."
                )
            case .itemFailed(let error, let file):
                UserMessages.describe(error, file: file)
            }
        }
    }

    private let jobs: JobCenter
    private let settings: SettingsStore
    private let pasteboard: NSPasteboard
    private let reveal: ([URL]) -> Void
    private let openTerminal: (URL, URL) async throws -> Void
    private var terminated = false

    init(
        jobs: JobCenter, settings: SettingsStore, pasteboard: NSPasteboard = .general,
        reveal: @escaping ([URL]) -> Void = { NSWorkspace.shared.activateFileViewerSelecting($0) },
        openTerminal: @escaping (URL, URL) async throws -> Void = { folder, application in
            _ = try await NSWorkspace.shared.open(
                [folder], withApplicationAt: application, configuration: NSWorkspace.OpenConfiguration())
        }
    ) {
        self.jobs = jobs
        self.settings = settings
        self.pasteboard = pasteboard
        self.reveal = reveal
        self.openTerminal = openTerminal
    }

    func prepareForTermination() {
        terminated = true
    }

    @discardableResult
    func execute(_ request: HostCommandRequest) async throws -> BatchOutcome? {
        guard !terminated else { return nil }
        let selection = try request.paths.map { path -> URL in
            guard let url = RequestPath.fileURL(for: path) else { throw Failure.invalidSelection }
            return url
        }
        guard !selection.isEmpty else { throw Failure.invalidSelection }
        switch request.action.command {
        case .newFile:
            return try await createFile(request.action.preset, in: selection)
        case .copyPath:
            guard let preset = request.action.preset, let format = PathFormat(rawValue: preset) else {
                throw Failure.invalidSelection
            }
            pasteboard.clearContents()
            guard pasteboard.setString(FinderPaths.copyText(for: selection, format: format), forType: .string) else {
                throw Failure.pasteboardWrite
            }
        case .openTerminal:
            try await openTerminal(for: selection)
        case .update, .preview:
            throw Failure.invalidSelection
        }
        return nil
    }

    nonisolated static func describe(_ error: any Error, paths: [String]) -> String {
        if let failure = error as? Failure { return failure.localizedDescription }
        let fallback = paths.first.map { URL(fileURLWithPath: $0) } ?? URL(fileURLWithPath: "/")
        return mapItemError(error, for: fallback).localizedDescription
    }

    private func entryMetadata(of url: URL) throws -> stat {
        var metadata = stat()
        guard lstat(url.path, &metadata) == 0 else {
            let error = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            throw Self.mapItemError(error, for: url)
        }
        return metadata
    }

    private func validatedFolder(_ selection: [URL]) throws -> URL {
        guard selection.count == 1, let selected = selection.first else { throw Failure.invalidFolder }
        let metadata = try entryMetadata(of: selected)
        guard metadata.st_mode & S_IFMT == S_IFDIR else { throw Failure.invalidFolder }
        let isPackage: Bool
        do {
            isPackage = try selected.resourceValues(forKeys: [.isPackageKey]).isPackage == true
        } catch {
            throw Self.mapItemError(error, for: selected)
        }
        let directory = URL(fileURLWithPath: selected.path, isDirectory: true)
        guard !isPackage, FileKind(fileURL: directory) == .folder else { throw Failure.invalidFolder }
        return directory
    }

    private func createFile(_ preset: String?, in selection: [URL]) async throws -> BatchOutcome? {
        let destination = try validatedFolder(selection)
        guard let preset, let kind = NewFileTemplate.BuiltIn(rawValue: preset),
            settings.enabledNewFileTemplates.contains(kind)
        else { throw Failure.invalidTemplate }
        let template = try NewFileTemplate.builtIn(kind, defaultBaseName: String(localized: "Untitled"))
        let outcome = await jobs.run(
            OperationRequest(op: .folderNewFile, options: .folder(.newFile(template)), inputs: [destination])
        ).value
        let outputs =
            outcome?.outcomes.flatMap { result -> [URL] in
                if case .succeeded(let outputs, _) = result { return outputs }
                return []
            } ?? []
        if !outputs.isEmpty, !terminated { reveal(outputs) }
        return outcome
    }

    private func openTerminal(for selection: [URL]) async throws {
        guard selection.count == 1, let selected = selection.first else { throw Failure.invalidSelection }
        let metadata = try entryMetadata(of: selected)
        let isDirectory = metadata.st_mode & S_IFMT == S_IFDIR
        let isPackage: Bool
        if isDirectory {
            do {
                isPackage = try selected.resourceValues(forKeys: [.isPackageKey]).isPackage == true
            } catch {
                throw Self.mapItemError(error, for: selected)
            }
        } else {
            isPackage = false
        }
        let directory = URL(fileURLWithPath: selected.path, isDirectory: isDirectory && !isPackage)
        guard let folder = FinderPaths.terminalDirectory(for: [directory]) else { throw Failure.invalidSelection }
        let application = settings.terminalApplicationURL
        guard Self.canOpenTerminal(application) else { throw Failure.missingTerminal(application) }
        do {
            try await openTerminal(folder, application)
        } catch let failure as Failure {
            throw failure
        } catch {
            throw Self.mapItemError(error, for: folder)
        }
    }

    nonisolated static func canOpenTerminal(_ application: URL) -> Bool {
        guard application.isFileURL, let executable = Bundle(url: application)?.executableURL else { return false }
        return FileManager.default.isExecutableFile(atPath: executable.path)
    }

    private nonisolated static func mapItemError(_ error: any Error, for url: URL) -> Failure {
        if let failure = error as? Failure { return failure }
        if isMissingFileError(error as NSError) {
            return .itemFailed(.retryInputMissing, file: url.lastPathComponent)
        }
        return .itemFailed(EngineError.wrapping(error, path: url.path), file: url.lastPathComponent)
    }

    private nonisolated static func isMissingFileError(_ error: NSError) -> Bool {
        let missing: Bool =
            switch error.domain {
            case NSCocoaErrorDomain:
                error.code == NSFileNoSuchFileError || error.code == NSFileReadNoSuchFileError
            case NSPOSIXErrorDomain:
                error.code == Int(ENOENT)
            default:
                false
            }
        if missing { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isMissingFileError) ?? false
    }
}
