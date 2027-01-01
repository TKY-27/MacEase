import AVFoundation
import Formats
import Foundation
import MenuCatalog

/// The host localizes these per file.
public enum EngineError: Error, Equatable, Sendable {
    case decodeFailed(String)
    case presentationExport(PresentationExportFailure)
    case protectionAuthenticationFailed
    case protectionDiskFull
    case insufficientDiskSpace(requiredBytes: Int64, availableBytes: Int64)
    case fallbackToolMissing
    case fallbackConversionUnfaithful(String)
    case nonFiniteAudioSample
    case encodeFailed(String)
    case commitFailed(String)
    case historyPersistenceFailed
    case unsupportedCodec(String)
    case audioChannelLayoutUnsupported
    case audioMetadataUnsupported
    case audioCopyUnsupported
    case audioCopyTimingUnsupported
    case imageGainMapUnsupported
    case imageSequenceUnsupported
    case imageJoinSequence(String)
    case imageJoinHDR(String)
    case imageLoopCountUnsupported
    case imageTransparencyUnsupported
    case imageHDRUnsupported
    case imageMetadataUnsupported([MetadataField])
    case hdrConversionUnsupported
    case sdrVerificationFailed
    case videoAlphaUnsupported
    case videoHDRUnsupported
    case videoDolbyVisionUnsupported
    case videoMetadataUnsupported([VideoMetadataProperty])
    case videoDisplayTransformUnsupported
    case duplicateArchiveRootName(String)
    case permissionDenied(PermissionLocation)
    case cancelled
    case targetUnreachable(smallestBytes: Int64)
    case pngTargetNotReached
    case retryInputMissing
    case retryInputChanged
    case invalidInput(InvalidInput)
    case missingCapability(Capability)
    case unexpected(String)
}

public enum PresentationExportFailure: Equatable, Sendable {
    case unavailable
    case unreadable
    case resourceLimit
    case hiddenSlides
    case hiddenCells
    case hiddenContent
}

public enum PermissionLocation: String, Codable, Sendable {
    case desktop
    case documents
    case downloads
    case removableVolume
    case networkVolume
    case trash
    case other

    public init(path: String) {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home + "/Desktop/") {
            self = .desktop
        } else if path.hasPrefix(home + "/Documents/") {
            self = .documents
        } else if path.hasPrefix(home + "/Downloads/") {
            self = .downloads
        } else if path.hasPrefix(home + "/.Trash/") || path.contains("/.Trashes/") {
            self = .trash
        } else if path.hasPrefix("/Volumes/") {
            // Unreadable volumes are reported as removable.
            let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsLocalKey])
            self = values?.volumeIsLocal == false ? .networkVolume : .removableVolume
        } else {
            self = .other
        }
    }
}

public enum UnpreservedStream: String, CaseIterable, Codable, Hashable, Sendable {
    case video
    case audio
    case subtitle
    case closedCaption
    case timecode
    case chapter
    case attachment
    case metadata
    case data
}

public enum InvalidInput: Equatable, Sendable {
    case tooLarge(limitBytes: Int64)
    case jsonSyntax(line: Int, column: Int)
    case jsonNotFlatArray(path: String)
    case textEncodingUndetected
    case unmappableCharacter(line: Int)
    case emptyInput
    case imageNotAnimated
    case noPages
    case encrypted
    case pdfCopyingNotAllowed
    case pdfPrintingNotAllowed
    case unsupportedVideoPreset
    case tooFewFiles(minimum: Int)
    case malformed(String)
    case passwordRequired
    case wrongPassword
    case unsafeArchivePath(String)
    case archiveNameEncodingUnsupported
    case archiveNameInspectionLimit(ArchiveInspectionLimit)
    case archiveNameCollision(first: String, second: String)
    case archiveLegacyFeatureUnsupported(ArchiveExtractionFeature)
    case wrappedZIPArchive
    case unsupportedArchive
    case archiveExpandsTooMuch(limitBytes: Int64)
    case tooLong(limitSeconds: Double)
    case multipleTracks
    case unpreservedStreams([UnpreservedStream])
    case chainedStream
    case unsupportedFileType
    case joinedImageTooLarge
    case frameMemoryExceeded
    case invalidAnimationRange
    case videoSegmentNotFound
    case cannotReverseFreeze
    case segmentAlreadyReversed
    case invalidNumericParameter
    case externalMediaReference
}

public enum Capability: String, Equatable, Sendable {
    case appleIntelligence
    case speechAssets
    case translationModel
    case textRecognition
}

public enum SkipReason: Equatable, Sendable {
    case kindMismatch(expected: FileKind)
    case isDirectory
    case notADirectory
    case alreadyDone
    case identicalFiles
    case alreadySDR
    case outputNotSmaller
    case noUpscale
    case nothingToRemove
    case changedSinceScan
    case noTextFound
    case undoTrashItemMissing
    case undoOutputChanged
    case undoOriginalOccupied
}

extension EngineError {
    static func isOutOfSpace(_ error: any Error) -> Bool {
        if case EngineError.insufficientDiskSpace = error { return true }
        let failure = error as NSError
        return [failure, failure.userInfo[NSUnderlyingErrorKey] as? NSError].compactMap { $0 }.contains {
            switch $0.domain {
            case NSCocoaErrorDomain: $0.code == NSFileWriteOutOfSpaceError
            case NSPOSIXErrorDomain: $0.code == Int(ENOSPC) || $0.code == Int(EDQUOT)
            case AVFoundationErrorDomain: $0.code == AVError.Code.diskFull.rawValue
            default: false
            }
        }
    }

    init(_ format: FormatError) {
        switch format {
        case .nonFiniteAudioSample: self = .nonFiniteAudioSample
        case .frameMemoryExceeded: self = .invalidInput(.frameMemoryExceeded)
        case .inputTooLarge(let limitBytes): self = .invalidInput(.tooLarge(limitBytes: limitBytes))
        case .unsupportedArchive: self = .invalidInput(.unsupportedArchive)
        case .unsupported(let name): self = .unsupportedCodec(name)
        case .corrupt(let detail), .decoderFailure(let detail): self = .decodeFailed(detail)
        case .encoderFailure(let detail): self = .encodeFailed(detail)
        case .io(let detail): self = .unexpected(detail)
        }
    }

    public static func wrapping(
        _ error: any Error,
        path: String,
        otherwise: (String) -> EngineError = EngineError.unexpected
    ) -> EngineError {
        if let engineError = error as? EngineError { return engineError }
        if let toolFailure = error as? MediaToolProcess.Failure { return toolFailure.engineError(path: path) }
        if let availability = error as? ActivityAvailability {
            switch availability {
            case .missing: return .retryInputMissing
            case .changed: return .retryInputChanged
            default: break
            }
        }
        if let oggError = error as? OggReadError {
            switch oggError {
            case .chainedStream: return .invalidInput(.chainedStream)
            case .multiplexedStream(let streams):
                return .invalidInput(.unpreservedStreams(MediaInput.unpreservedStreams(from: streams)))
            }
        }
        if let archiveError = error as? ArchiveError { return ArchivePlanner.engineError(archiveError) }
        if let format = error as? FormatError { return EngineError(format) }
        if error is CancellationError { return .cancelled }
        if UntrustedMediaAsset.isReferenceForbidden(error) {
            return .invalidInput(.externalMediaReference)
        }
        let nsError = error as NSError
        if isPermissionError(nsError)
            || (nsError.userInfo[NSUnderlyingErrorKey] as? NSError).map(isPermissionError) == true
        {
            return .permissionDenied(PermissionLocation(path: nsError.userInfo[NSFilePathErrorKey] as? String ?? path))
        }
        return otherwise("\(nsError.domain) \(nsError.code)")
    }

    private static func isPermissionError(_ error: NSError) -> Bool {
        switch error.domain {
        case NSCocoaErrorDomain:
            [NSFileReadNoPermissionError, NSFileWriteNoPermissionError, NSFileWriteVolumeReadOnlyError].contains(
                error.code)
        case NSPOSIXErrorDomain: [Int(EPERM), Int(EACCES), Int(EROFS)].contains(error.code)
        default: false
        }
    }
}
