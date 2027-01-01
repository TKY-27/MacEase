import AppKit
import Engine
import MenuCatalog

enum IssueArea: String, CaseIterable, Identifiable, Sendable {
    case finderMenu = "Finder Menu"
    case finderPreviewAndStorageBar = "Finder Preview & Storage Bar"
    case mediaDownload = "Media Download"
    case renameAndFolders = "Renaming & Folders"
    case imagesAndPhotos = "Images & Photos"
    case videoAndAudio = "Video & Audio"
    case pdfAndDocuments = "PDF & Documents"
    case archives = "Archives"
    case organization = "Organization"
    case general = "General"

    var id: Self { self }

    init(operation: OperationID?) {
        switch operation {
        case .folderDownloadMedia: self = .mediaDownload
        case .folderOrganize: self = .organization
        case .folderCompress: self = .archives
        case .imageAIRename, .pdfAIRename: self = .renameAndFolders
        default:
            switch operation?.kind {
            case .image: self = .imagesAndPhotos
            case .audio, .video: self = .videoAndAudio
            case .pdf, .document, .text, .plist: self = .pdfAndDocuments
            case .archive: self = .archives
            case .folder: self = .renameAndFolders
            case .any, nil: self = .general
            }
        }
    }
}

enum IssueFailureCategory: String, CaseIterable, Identifiable, Sendable {
    case none = "Unspecified"
    case permissionDenied = "Permission Denied"
    case unsupportedFormat = "Unsupported Format"
    case corruptOrUnreadableInput = "Unreadable Input"
    case unpreservedStreams = "Unpreserved Streams"
    case networkOrExtractorFailed = "Download or Extraction Failed"
    case liveOrDRMProtected = "Live or DRM-Protected Media"
    case renameConflict = "Rename Conflict"
    case volumeUnsupported = "Unsupported Volume"
    case diskFull = "Insufficient Disk Space"
    case cancelled = "Cancelled"
    case toolUnavailable = "Tool Unavailable"
    case historyOrRecoveryFailed = "History or Recovery Failed"
    case internalFailure = "Internal Error"

    var id: Self { self }

    init(error: EngineError, operation: OperationID? = nil) {
        if error == .renameUnsupportedVolume {
            self = .volumeUnsupported
            return
        }
        if error == .renameRecoveryRequired {
            self = .historyOrRecoveryFailed
            return
        }
        switch error {
        case .permissionDenied, .protectionAuthenticationFailed: self = .permissionDenied
        case .protectionDiskFull, .insufficientDiskSpace: self = .diskFull
        case .fallbackToolMissing, .missingCapability, .presentationExport(.unavailable): self = .toolUnavailable
        case .presentationExport(.unreadable), .presentationExport(.resourceLimit): self = .corruptOrUnreadableInput
        case .presentationExport(.hiddenSlides), .presentationExport(.hiddenContent), .presentationExport(.hiddenCells):
            self = .unsupportedFormat
        case .cancelled: self = .cancelled
        case .historyPersistenceFailed: self = .historyOrRecoveryFailed
        case .duplicateArchiveRootName: self = .renameConflict
        case .decodeFailed:
            self = operation == .folderDownloadMedia ? .networkOrExtractorFailed : .corruptOrUnreadableInput
        case .nonFiniteAudioSample, .retryInputMissing, .retryInputChanged: self = .corruptOrUnreadableInput
        case .unsupportedCodec, .audioChannelLayoutUnsupported, .audioMetadataUnsupported, .audioCopyUnsupported,
            .audioCopyTimingUnsupported, .imageGainMapUnsupported, .imageSequenceUnsupported, .imageJoinSequence,
            .imageJoinHDR, .imageLoopCountUnsupported, .imageTransparencyUnsupported, .imageHDRUnsupported,
            .imageMetadataUnsupported, .hdrConversionUnsupported, .videoAlphaUnsupported, .videoHDRUnsupported,
            .videoDolbyVisionUnsupported, .videoMetadataUnsupported, .videoDisplayTransformUnsupported:
            self = .unsupportedFormat
        case .commitFailed:
            switch operation {
            case .folderRename, .folderAIRename, .imageAIRename, .pdfAIRename: self = .renameConflict
            default: self = .internalFailure
            }
        case .encodeFailed, .sdrVerificationFailed, .targetUnreachable, .pngTargetNotReached, .unexpected,
            .fallbackConversionUnfaithful:
            self = .internalFailure
        case .invalidInput(let reason):
            switch reason {
            case .unpreservedStreams: self = .unpreservedStreams
            case .archiveNameCollision: self = .renameConflict
            case .passwordRequired, .wrongPassword, .pdfCopyingNotAllowed, .pdfPrintingNotAllowed, .encrypted:
                self = .permissionDenied
            case .unsupportedFileType, .unsupportedArchive, .unsupportedVideoPreset, .archiveNameEncodingUnsupported,
                .archiveLegacyFeatureUnsupported, .wrappedZIPArchive, .multipleTracks, .chainedStream,
                .externalMediaReference, .imageNotAnimated:
                self = .unsupportedFormat
            case .tooLarge, .jsonSyntax, .jsonNotFlatArray, .textEncodingUndetected, .unmappableCharacter, .emptyInput,
                .noPages, .tooFewFiles, .malformed, .unsafeArchivePath, .archiveNameInspectionLimit,
                .archiveExpandsTooMuch,
                .tooLong, .joinedImageTooLarge, .frameMemoryExceeded, .invalidAnimationRange, .videoSegmentNotFound,
                .cannotReverseFreeze, .segmentAlreadyReversed, .invalidNumericParameter:
                self = .corruptOrUnreadableInput
            }
        }
    }
}

struct IssueFailureContext: Hashable, Sendable {
    let area: IssueArea
    let operation: OperationID?
    let category: IssueFailureCategory
}

extension IssueFailureContext {
    init(error: EngineError, operation: OperationID? = nil) {
        self.init(
            area: IssueArea(operation: operation), operation: operation,
            category: IssueFailureCategory(error: error, operation: operation))
    }
}

struct IssueEnvironmentSummary: Equatable, Sendable {
    let appVersion: String
    let macOSVersion: String
    let architecture: String
    let finderExtensionEnabled: Bool
    let installedInApplications: Bool
    let isTranslocated: Bool
    let accessibilityTrusted: Bool
    let bundledToolsReady: Bool
    let historyHealthy: Bool

    init(
        appVersion: String, macOSVersion: String, architecture: String, finderExtensionEnabled: Bool,
        installedInApplications: Bool, isTranslocated: Bool, accessibilityTrusted: Bool, bundledToolsReady: Bool,
        historyHealthy: Bool
    ) {
        // Version-shaped values only, even from bundle metadata.
        self.appVersion =
            appVersion.wholeMatch(of: #/[0-9]{1,5}(\.[0-9]{1,5}){0,3}( \([0-9]{1,10}\))?/#) != nil
            ? appVersion : "unknown"
        self.macOSVersion =
            macOSVersion.wholeMatch(of: #/[0-9]{1,3}(\.[0-9]{1,3}){1,2}/#) != nil
            ? macOSVersion : "unknown"
        self.architecture = ["arm64", "x86_64"].contains(architecture) ? architecture : "unknown"
        self.finderExtensionEnabled = finderExtensionEnabled
        self.installedInApplications = installedInApplications
        self.isTranslocated = isTranslocated
        self.accessibilityTrusted = accessibilityTrusted
        self.bundledToolsReady = bundledToolsReady
        self.historyHealthy = historyHealthy
    }

    fileprivate var health: String {
        """
        Finder extension enabled: \(finderExtensionEnabled)
        Installed in Applications: \(installedInApplications)
        Translocated: \(isTranslocated)
        Accessibility trusted: \(accessibilityTrusted)
        Bundled tools ready: \(bundledToolsReady)
        History healthy: \(historyHealthy)
        """
    }
}

struct IssueReportDraft: Equatable, Sendable {
    var area: IssueArea = .general
    var operation: OperationID?
    var category: IssueFailureCategory = .none
    var includesEnvironment = false
    let environment: IssueEnvironmentSummary

    private var title: String { "[Bug] \(area.rawValue): \(category.rawValue)" }
    private var actual: String {
        ["Area: \(area.rawValue)", operation.map { "Operation: \($0.rawValue)" }, "Failure: \(category.rawValue)"]
            .compactMap { $0 }.joined(separator: "\n")
    }
    private var platform: String { "macOS \(environment.macOSVersion) (\(environment.architecture))" }

    func gitHubIssueURL() -> URL? {
        var components = URLComponents()
        components.scheme = "https"
        components.host = "github.com"
        components.path = "/TKY-27/MacEase/issues/new"
        var fields = [
            URLQueryItem(name: "template", value: "bug_report.yml"),
            URLQueryItem(name: "title", value: title),
            URLQueryItem(name: "actual", value: actual),
        ]
        if includesEnvironment {
            fields += [
                URLQueryItem(name: "version", value: environment.appVersion),
                URLQueryItem(name: "macos", value: platform),
                URLQueryItem(name: "logs", value: environment.health),
            ]
        }
        components.queryItems = fields
        guard let url = components.url, url.absoluteString.utf8.count <= 6_000 else { return nil }
        return url
    }

    func formattedReport() -> String {
        let summary = "## \(title)\n\n\(actual)"
        guard includesEnvironment else { return summary }
        return "\(summary)\n\nMacEase \(environment.appVersion)\n\(platform)\n\(environment.health)"
    }

    @MainActor
    func copy(to pasteboard: NSPasteboard = .general) -> Bool {
        pasteboard.prepareForNewContents(with: .currentHostOnly)
        return pasteboard.setString(formattedReport(), forType: .string)
    }
}
