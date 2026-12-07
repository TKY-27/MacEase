import AppKit
import UniformTypeIdentifiers

/// Save panel for exports that never replace.
@MainActor
final class NewFileSavePanel: NSObject, NSOpenSavePanelDelegate {
    let panel = NSSavePanel()

    init(suggestedName: String, contentType: UTType? = nil) {
        super.init()
        panel.nameFieldStringValue = suggestedName
        if let contentType { panel.allowedContentTypes = [contentType] }
        panel.message = String(
            localized: "Existing files are never replaced. Choose a name that isn’t taken.",
            comment: "Save panel note for exports that keep existing files")
        panel.delegate = self
    }

    func run() -> URL? { panel.runModal() == .OK ? panel.url : nil }

    /// Runs before AppKit's Replace question.
    func panel(_ sender: Any, userEnteredFilename filename: String, confirmed okFlag: Bool) -> String? {
        guard okFlag, let directory = panel.directoryURL,
            let error = Self.takenNameError(filename, in: directory, contentTypes: panel.allowedContentTypes)
        else { return filename }
        panel.presentError(error, modalFor: panel, delegate: nil, didPresent: nil, contextInfo: nil)
        return nil
    }

    /// Foundation's own wording; links count too.
    static func takenNameError(_ filename: String, in directory: URL, contentTypes: [UTType]) -> CocoaError? {
        var name = filename
        if let type = contentTypes.first, let suffix = type.preferredFilenameExtension,
            UTType(filenameExtension: (filename as NSString).pathExtension)?.conforms(to: type) != true
        {
            name += "." + suffix
        }
        let url = directory.appending(path: name)
        var status = stat()
        guard url.withUnsafeFileSystemRepresentation({ $0.map { lstat($0, &status) == 0 } ?? false }) else {
            return nil
        }
        return CocoaError(
            .fileWriteFileExists,
            userInfo: [
                NSFilePathErrorKey: url.path,
                NSLocalizedRecoverySuggestionErrorKey: String(
                    localized: "Choose another name.", comment: "Save panel taken-name recovery"),
            ])
    }
}
