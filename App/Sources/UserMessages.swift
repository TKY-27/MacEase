import Engine
import Formats
import Foundation
import MenuCatalog

enum UserMessages {
    static func noteCount(_ count: Int) -> String {
        count == 1 ? String(localized: "1 note") : String(localized: "\(count) notes")
    }

    static func technicalDetail(_ error: EngineError) -> String? {
        switch error {
        case .renameConflict, .renameRecoveryRequired, .nestedRenameTargets, .renameUnsupportedVolume,
            .renameGroupAborted:
            nil
        case .decodeFailed(let detail), .encodeFailed(let detail), .commitFailed(let detail),
            .unexpected(let detail), .unsupportedCodec(let detail), .fallbackConversionUnfaithful(let detail),
            .invalidInput(.malformed(let detail)):
            detail.isEmpty ? nil : detail
        default: nil
        }
    }

    static func describeResult(_ error: EngineError, file: String) -> String {
        if case .invalidInput(.malformed) = error {
            return String(
                localized:
                    "Couldn’t process “\(file)”: the input or settings could not be accepted. Check them and retry.")
        }
        return describe(error, file: file)
    }

    /// Download reasons are already user-facing.
    static func describeDownloadFailure(_ error: EngineError, title: String) -> String {
        guard case .decodeFailed(let reason) = error, !reason.isEmpty else {
            return describeResult(error, file: title)
        }
        let localizedReason = downloadReason(reason)
        if title.isEmpty { return localizedReason }
        return String(localized: "Couldn’t download “\(title)”: \(localizedReason)")
    }

    static func downloadReason(_ reason: String) -> String {
        if let match = reason.wholeMatch(of: #/Media tool failed \(exit (-?\d+)\)/#), let status = Int(match.1) {
            return String(localized: "Media tool failed (exit \(status))")
        }
        return String(localized: String.LocalizationValue(reason))
    }

    static func describeDownloadRequestError(_ error: Error) -> String {
        if case EngineError.invalidInput(.malformed(let reason)) = error { return downloadReason(reason) }
        return describeActivity(error)
    }

    static func sizeChange(original: Int64, output: Int64) -> String {
        let fraction = Double(output - original) / Double(original)
        if fraction > 0 {
            return String(localized: "Size increased by \(fraction.formatted(.percent.precision(.fractionLength(1))))")
        }
        return String(localized: "Size reduced by \((-fraction).formatted(.percent.precision(.fractionLength(1))))")
    }

    static func describeUndo(_ outcomes: [UndoOutcome]) -> (body: String, failed: Bool) {
        let restored = outcomes.filter { $0 == .restored }.count
        let failure = outcomes.lazy.compactMap { outcome -> String? in
            guard case .failed(let error, let path) = outcome else { return nil }
            let file = URL(fileURLWithPath: path).lastPathComponent
            if error == .permissionDenied(.other) {
                return String(
                    localized:
                        "Couldn’t restore “\(file)”. Check the file lock and folder permissions, then try Undo again.")
            }
            return UserMessages.describeResult(error, file: file)
        }.first
        let problem =
            failure
            ?? outcomes.lazy.compactMap { outcome -> String? in
                guard case .skipped(let reason, let path) = outcome else { return nil }
                return UserMessages.describe(reason, file: URL(fileURLWithPath: path).lastPathComponent)
            }.first
        let summary = String(localized: "\(restored) of \(outcomes.count) restored", comment: "Undo notification body")
        return ([summary, problem].compactMap { $0 }.joined(separator: "\n"), failure != nil)
    }

    static func describeHistoryError(_ error: Error) -> String {
        if let failure = error as? UndoFailure {
            switch failure {
            case .batchRunning:
                return String(
                    localized: "This operation is still running. Undo it after it finishes.",
                    comment: "Explains why running batches cannot undo")
            case .historySaveFailedAfterRestore(let outcomes):
                let warning = String(
                    localized:
                        "MacEase couldn’t save the updated undo history. Check free disk space and access to the history folder."
                )
                return describeUndo(outcomes).body + "\n" + warning
            }
        }
        return describe(
            EngineError.wrapping(error, path: "", otherwise: { _ in .historyPersistenceFailed }),
            file: String(localized: "Undo history"))
    }

    static func describeActivity(_ error: Error) -> String {
        guard let reason = error as? ActivityAvailability else {
            return describe(EngineError.wrapping(error, path: ""), file: "")
        }
        switch reason {
        case .unsupported:
            return String(
                localized: "Only still images that were compressed or converted successfully can be compared.")
        case .unavailable:
            return String(localized: "This result is no longer available.")
        case .missing(let file):
            return String(localized: "“\(file)” is missing. Select an existing file in Finder and run a new operation.")
        case .changed(let file):
            return String(localized: "“\(file)” changed since this operation. Run a new operation from Finder.")
        case .animatedOrMultipage:
            return String(localized: "Animated and multipage images cannot be compared.")
        }
    }

    static func describe(_ phase: ItemPhase) -> String {
        switch phase {
        case .queued: String(localized: "Queued")
        case .preparing: String(localized: "Preparing")
        case .convertingInput: String(localized: "Converting input")
        case .decoding: String(localized: "Decoding")
        case .searching: String(localized: "Finding target size")
        case .encoding: String(localized: "Encoding")
        case .optimizing: String(localized: "Optimizing PNG")
        case .verifying: String(localized: "Verifying")
        case .saving: String(localized: "Saving output")
        case .finished: String(localized: "Finished")
        case .downloading: String(localized: "Downloading")
        case .converting: String(localized: "Converting")
        case .extractingInPlace: String(localized: "Extracting")
        }
    }

    private static func videoMetadataProperties(_ properties: [VideoMetadataProperty]) -> String {
        properties.map { property in
            switch property {
            case .descriptiveMetadata: String(localized: "video metadata")
            case .trackMetadata: String(localized: "track playback settings")
            case .language: String(localized: "track language")
            case .volume: String(localized: "track volume")
            case .enabledState: String(localized: "track enabled state")
            case .alternateGroups: String(localized: "alternate track groups")
            }
        }.formatted(.list(type: .and))
    }

    static func unpreservedStreams(_ streams: [UnpreservedStream], titleCase: Bool = false) -> String {
        streams.map { stream in
            let name =
                switch stream {
                case .video: String(localized: "extra video", comment: "Video tracks after the first")
                case .audio: String(localized: "extra audio", comment: "Audio tracks after the first")
                case .subtitle: String(localized: "subtitles")
                case .closedCaption: String(localized: "closed captions")
                case .timecode: String(localized: "timecode")
                case .chapter: String(localized: "chapters")
                case .attachment: String(localized: "attachments")
                case .metadata: String(localized: "timed metadata")
                case .data: String(localized: "other data")
                }
            return titleCase ? name.localizedCapitalized : name
        }.formatted(.list(type: .and))
    }

    /// Effect of leaving one kind out.
    static func consequence(of stream: UnpreservedStream, operation: OperationID? = nil) -> String {
        if operation == .folderDownloadMedia {
            switch stream {
            case .audio:
                return String(
                    localized: "The download keeps the first audio track. Secondary audio tracks are left out.")
            case .video:
                return String(
                    localized: "The download keeps the first video track. Alternate video tracks are left out.")
            case .subtitle: return String(localized: "The downloaded file will not contain embedded subtitles.")
            default: break
            }
        }
        if stream == .audio {
            switch operation {
            case .videoRemoveAudio:
                return String(localized: "Extra audio: all audio tracks are removed.")
            case .videoThumbnail, .videoToGIF, .videoToAPNG, .videoToAnimatedWebP, .videoSubtitles, .audioSubtitles:
                return String(localized: "Extra audio: the output contains no audio tracks.")
            case .audioEnhance:
                return String(localized: "Extra audio: only the first audio track is used to create the output.")
            default: break
            }
        }
        if stream == .video {
            switch operation {
            case .videoExtractAudio, .videoSubtitles, .audioConvert, .audioCompress, .audioNormalize, .audioTrim,
                .audioEnhance, .audioSubtitles:
                return String(localized: "Extra video: the output contains no video tracks.")
            case .videoThumbnail, .videoToGIF, .videoToAPNG, .videoToAnimatedWebP:
                return String(localized: "Extra video: only the first video track is used to create the output.")
            default: break
            }
        }
        return switch stream {
        case .video: String(localized: "Extra video: only the first video track is kept.")
        case .audio: String(localized: "Extra audio: only the first audio track is kept.")
        case .subtitle: String(localized: "Subtitles: they can no longer be turned on during playback.")
        case .closedCaption: String(localized: "Closed captions: they can no longer be turned on during playback.")
        case .timecode:
            String(
                localized:
                    "Timecode: editing apps use it to line up clips. Leaving it out doesn’t affect picture or sound.")
        case .chapter: String(localized: "Chapters: you can no longer jump from chapter to chapter.")
        case .attachment:
            String(localized: "Attachments: files stored inside, such as cover art or fonts, are left out.")
        case .metadata:
            String(localized: "Timed metadata: details that change over time, such as location, are left out.")
        case .data:
            String(
                localized:
                    "Other data: things like markers or sensor readings are left out. Most players don’t use them.")
        }
    }

    static func streamsStatement(file: String, streams: [UnpreservedStream]) -> String {
        String(localized: "“\(file)” contains \(unpreservedStreams(streams)), which MacEase can’t carry over.")
    }

    static var streamsListIntroduction: String {
        String(localized: "These files contain content MacEase can’t carry over:")
    }

    static func streamsListLine(file: String, streams: [UnpreservedStream]) -> String {
        String(localized: "“\(file)”: \(unpreservedStreams(streams))")
    }

    static func confirmationCount(_ count: Int) -> String {
        count == 1
            ? String(localized: "1 file needs your confirmation.", comment: "Activity status")
            : String(localized: "\(count) files need your confirmation.", comment: "Activity status")
    }

    static func continueWithout(_ streams: [UnpreservedStream]) -> String {
        streams.count > namedStreamLimit
            ? String(localized: "Continue Without Them", comment: "Runs the operation, leaving the listed content out")
            : String(
                localized: "Continue Without \(unpreservedStreams(streams, titleCase: true))",
                comment: "Runs the operation, leaving the named content out")
    }

    /// Longer lists make buttons unreadable.
    static let namedStreamLimit = 2

    static func streamOmissionConsequence(files: [String], replacesOriginals: Bool) -> String {
        switch (replacesOriginals, files.count == 1 ? files.first : nil) {
        case (true, let file?):
            String(
                localized:
                    "If you continue, “\(file)” is replaced. The original moves to the Trash, and you can undo this.")
        case (true, nil):
            String(
                localized:
                    "If you continue, these \(files.count) files are replaced. The originals move to the Trash, and you can undo this."
            )
        case (false, let file?):
            String(localized: "If you continue, a new file is made and “\(file)” stays as it is.")
        case (false, nil):
            String(localized: "If you continue, new files are made and the originals stay as they are.")
        }
    }

    static func continuedWithout(_ streams: [UnpreservedStream]) -> String {
        String(
            localized: "Continued without \(unpreservedStreams(streams)). The new result is below.",
            comment: "Activity note after the user agreed to leave content out")
    }

    private static func metadataClasses(_ fields: [MetadataField]) -> String {
        fields.map { field in
            switch field {
            case .exif, .gps, .makerNotes, .comments: "EXIF"
            case .xmp: "XMP"
            case .iptc: "IPTC"
            }
        }.formatted(.list(type: .and))
    }

    static func describe(_ error: EngineError, file: String) -> String {
        switch error {
        case .retryInputMissing:
            String(localized: "“\(file)” is missing. Select an existing file in Finder and run a new operation.")
        case .retryInputChanged:
            String(localized: "“\(file)” changed since this operation. Run a new operation from Finder.")
        case .decodeFailed:
            String(
                localized:
                    "Couldn’t read “\(file)”: decoding failed. Check that the file opens in another app, then retry.")
        case .presentationExport(.unavailable):
            String(localized: "The Office converter is missing or damaged. Reinstall MacEase and try again.")
        case .presentationExport(.unreadable):
            String(localized: "Couldn’t convert “\(file)”. Save a new copy in the original app and try again.")
        case .presentationExport(.resourceLimit):
            String(localized: "“\(file)” exceeds the conversion limits. Split the document into smaller files.")
        case .presentationExport(.hiddenSlides):
            String(localized: "“\(file)” contains hidden slides. Remove them from a copy before converting it.")
        case .presentationExport(.hiddenCells):
            String(
                localized:
                    "“\(file)” contains hidden sheets, rows or columns, or a number format that hides values. Review a copy and remove private data before converting it."
            )
        case .presentationExport(.hiddenContent):
            String(
                localized:
                    "“\(file)” contains hidden content or tracked deletions. Review and remove them from a copy before converting it."
            )
        case .protectionAuthenticationFailed:
            String(
                localized:
                    "Couldn’t unlock “\(file)”: the password is incorrect or the file is damaged. Check the password or use an intact copy."
            )
        case .protectionDiskFull:
            String(localized: "Couldn’t protect “\(file)”: there is not enough disk space. Free up space, then retry.")
        case .insufficientDiskSpace(let required, let available):
            String(
                localized:
                    "Couldn’t process “\(file)”: not enough disk space (needs about \(byteCount(required)), \(byteCount(available)) available). Free up space and retry."
            )
        case .fallbackToolMissing:
            String(
                localized:
                    "Couldn’t read “\(file)”: the media converter component is missing. Reinstall MacEase and retry."
            )
        case .fallbackConversionUnfaithful:
            String(
                localized:
                    "Couldn’t process “\(file)”: the file couldn’t be converted faithfully. Nothing was changed."
            )
        case .nonFiniteAudioSample:
            String(
                localized:
                    "Couldn’t read “\(file)”: its audio contains invalid samples. Export a new copy in another audio app."
            )
        case .encodeFailed:
            String(
                localized:
                    "Couldn’t convert “\(file)”: encoding failed. Try another output format or different settings.")
        case .renameConflict:
            String(localized: "Can’t rename “\(file)” because the new name is already in use. Refresh the preview.")
        case .renameRecoveryRequired:
            String(localized: "Some names could not be restored. Resolve any name conflicts and try again.")
        case .nestedRenameTargets:
            String(localized: "Select either the parent folder or its subfolders, then try again.")
        case .renameUnsupportedVolume:
            String(localized: "This volume can’t safely rename a sequence. Try again on an APFS volume.")
        case .renameGroupAborted:
            String(localized: "“\(file)” was kept because another item in the group could not be renamed.")
        case .commitFailed:
            String(
                localized:
                    "Couldn’t save “\(file)”: saving failed. Check free disk space and folder access, then retry.")
        case .historyPersistenceFailed:
            String(
                localized:
                    "Further file changes were stopped because undo history could not be saved. Check free disk space and access to the history folder, then retry.",
                comment: "Avoids implying earlier commits were rolled back"
            )
        case .unsupportedCodec:
            String(
                localized:
                    "Couldn’t convert “\(file)”: the codec is unsupported. Choose a supported format or convert it in another app."
            )
        case .audioChannelLayoutUnsupported:
            String(
                localized:
                    "Couldn’t convert “\(file)”: this format cannot preserve its audio channel layout. Choose another output format."
            )
        case .audioCopyUnsupported:
            String(localized: "This audio can’t be extracted without converting it. Choose a format to convert to.")
        case .audioCopyTimingUnsupported:
            String(localized: "This audio’s timing can’t be kept without converting it. Choose a lossless format.")
        case .audioMetadataUnsupported:
            String(
                localized:
                    "“\(file)” cannot replace the original because its audio metadata cannot be preserved. Choose Save as New File.",
                comment: "Refuses audio metadata loss on replacement"
            )
        case .imageGainMapUnsupported:
            String(
                localized:
                    "Couldn’t edit “\(file)”: its HDR gain map cannot be preserved. Convert a copy to SDR before editing."
            )
        case .imageJoinSequence(let name):
            String(localized: "“\(name)” contains multiple frames or pages. Choose still images to join.")
        case .imageJoinHDR(let name):
            String(localized: "“\(name)” has no usable SDR base image. Convert a copy to SDR before joining.")
        case .imageSequenceUnsupported:
            String(
                localized:
                    "Couldn’t convert “\(file)”: this format cannot preserve every frame or page. Choose a format that supports the full sequence."
            )
        case .imageLoopCountUnsupported:
            String(
                localized:
                    "Couldn’t convert “\(file)”: its animation loop count cannot be preserved. Choose another animation format."
            )
        case .imageTransparencyUnsupported:
            String(
                localized:
                    "“\(file)” cannot replace the original because the output would lose transparency. Choose Save as New File to flatten onto the configured background color."
            )
        case .imageHDRUnsupported:
            String(
                localized:
                    "“\(file)” cannot replace the original because the output would lose HDR. Choose Save as New File or Convert > SDR to tone-map it to SDR."
            )
        case .imageMetadataUnsupported(let fields):
            String(
                localized:
                    "“\(file)” cannot replace the original because the output would lose \(metadataClasses(fields)) metadata. Choose Save as New File."
            )
        case .hdrConversionUnsupported:
            String(
                localized:
                    "Couldn’t convert “\(file)” to SDR: this HDR content is unsupported. Export an SDR copy in another app."
            )
        case .sdrVerificationFailed:
            String(
                localized: "Couldn’t convert “\(file)” to SDR: output verification failed. Try another output format.")
        case .videoAlphaUnsupported:
            String(
                localized:
                    "“\(file)” cannot preserve transparency in this output. Choose Save as New File to flatten onto the video background color."
            )
        case .videoHDRUnsupported:
            String(
                localized:
                    "“\(file)” cannot replace the original because the output would lose HDR. Choose Save as New File or Convert > SDR to tone-map it to SDR."
            )
        case .videoDolbyVisionUnsupported:
            String(
                localized:
                    "“\(file)” cannot replace the original because the output would lose Dolby Vision dynamic metadata. Choose Save as New File.",
                comment: "Refuses Dolby Vision metadata loss")
        case .videoMetadataUnsupported(let properties):
            String(
                localized:
                    "“\(file)” cannot replace the original because the output would lose \(videoMetadataProperties(properties)). Choose Save as New File."
            )
        case .videoDisplayTransformUnsupported:
            String(
                localized:
                    "Couldn’t edit “\(file)”: its video display transform is unsupported. Export a new copy in another video app."
            )
        case .duplicateArchiveRootName(let name):
            String(
                localized: "Multiple selected folders are named “\(name)”. Rename one before creating the archive.",
                comment: "Archive roots must remain distinguishable"
            )
        case .permissionDenied(let location):
            String(
                localized:
                    "MacEase needs access to \(describe(location)) to process “\(file)”. Allow it in System Settings > Privacy & Security."
            )
        case .cancelled:
            String(localized: "Cancelled.")
        case .targetUnreachable(let smallest):
            String(
                localized:
                    "Couldn’t compress “\(file)” below the target: the smallest result was \(byteCount(smallest)). Choose a larger target size."
            )
        case .pngTargetNotReached:
            String(
                localized:
                    "“\(file)” could not reach the target size with these settings. Try a larger target size."
            )
        case .invalidInput(let reason):
            describe(reason, file: file)
        case .missingCapability(let capability):
            describe(capability)
        case .unexpected:
            String(
                localized:
                    "Couldn’t process “\(file)”: an unexpected error occurred. Retry, or report the error with its details."
            )
        }
    }

    static func describe(_ reason: SkipReason, file: String) -> String {
        switch reason {
        case .kindMismatch:
            String(localized: "The contents of “\(file)” don’t match its file extension.")
        case .isDirectory:
            String(localized: "“\(file)” is a folder.")
        case .notADirectory:
            String(localized: "“\(file)” is not a folder.")
        case .alreadyDone:
            String(localized: "“\(file)” needed no change.")
        case .identicalFiles:
            String(localized: "The two files are identical.")
        case .alreadySDR:
            String(localized: "“\(file)” is already SDR and was kept without re-encoding.")
        case .outputNotSmaller:
            String(localized: "“\(file)” can’t be made any smaller.")
        case .noUpscale:
            String(localized: "“\(file)” is already smaller than the requested size.")
        case .nothingToRemove:
            String(localized: "“\(file)” had nothing to remove.")
        case .changedSinceScan:
            String(
                localized: "“\(file)” changed after it was scanned, so it was kept.",
                comment: "Skip reason when a scanned duplicate or empty folder no longer qualifies"
            )
        case .noTextFound:
            String(localized: "No text was found in “\(file)”.")
        case .undoTrashItemMissing:
            String(localized: "The original of “\(file)” is no longer in the Trash.")
        case .undoOutputChanged:
            String(localized: "“\(file)” changed after MacEase saved it.")
        case .undoOriginalOccupied:
            String(localized: "Another file now uses the name “\(file)”.")
        }
    }

    static func describe(_ warning: ItemWarning) -> String {
        switch warning {
        case .presentationLayoutChanged:
            String(localized: "Animations are omitted. Check the exported slides before sharing.")
        case .spreadsheetLayoutChanged:
            String(localized: "Check sheet layouts, page breaks and calculated values before sharing the PDF.")
        case .spreadsheetValuesOnly:
            String(
                localized:
                    "CSV and TSV keep values only. Text that looks like a formula may start with an added apostrophe."
            )
        case .documentLayoutChanged:
            String(
                localized:
                    "Basic text and formatting kept; pagination, fields and revisions may change. TXT omits formatting and attachments."
            )
        case .documentImagesOmitted(let count):
            String(
                localized:
                    "\(count) pictures not kept: missing, linked, unreadable, in a format that can’t be shown, or over the size or page limits."
            )
        case .htmlOfflineContent:
            String(
                localized:
                    "Scripts and external resources omitted. PDF uses one continuous page; TXT keeps rendered text only."
            )
        case .structuredTextFormattingLost:
            String(
                localized:
                    "Supported values kept; comments, key order and source formatting omitted.")
        case .imageFlattened:
            String(
                localized:
                    "PSD layers flattened using the stored composite image.")
        case .imageTransparencyFlattened:
            String(
                localized:
                    "Transparency flattened onto the configured background color."
            )
        case .imageToneMappedToSDR:
            String(
                localized: "HDR tone-mapped to SDR: this output cannot preserve HDR.")
        case .videoToneMappedToSDR:
            String(
                localized: "HDR tone-mapped to SDR: this output cannot preserve HDR.")
        case .videoVariableFrameRateConverted:
            String(
                localized: "Variable frame timing converted to a constant frame rate; original kept.",
                comment: "Discloses variable frame rate conversion")
        case .videoTransparencyFlattened:
            String(
                localized: "Transparency flattened onto the video background color.")
        case .videoMetadataDropped(let properties):
            String(
                localized:
                    "Not kept: this output cannot preserve \(videoMetadataProperties(properties)).")
        case .streamsOmitted(let streams):
            String(
                localized:
                    "Left out, as you confirmed: \(unpreservedStreams(streams)).")
        case .imageMetadataDropped(let fields):
            String(
                localized:
                    "Metadata not kept: this format cannot store \(metadataClasses(fields))."
            )
        case .markdownUnsafeContentOmitted:
            String(localized: "Raw HTML, scripts and unsafe links omitted.")
        case .maskedContentDropped:
            String(
                localized:
                    "The HDR gain map was removed to keep masked areas hidden.")
        case .pngOptimizationSkipped:
            String(
                localized:
                    "Lossless PNG optimization was skipped because it would need too much memory."
            )
        case .imagePaletteReduced(let colors):
            String(localized: "Palette reduced to at most \(colors) colors.")
        case .imageDimensionsReduced:
            String(localized: "Image dimensions reduced.")
        case .unmappableCharactersReplaced:
            String(localized: "Characters unsupported by Shift_JIS replaced using the saved policy.")
        case .loudnessLimitedByPeak(let reached):
            String(
                localized:
                    "Loudness limited to \(reached.formatted(.number.precision(.fractionLength(1)))) LUFS to keep peaks below −1 dBTP."
            )
        case .keptAsDerived:
            String(localized: "Saved as a new file: this volume has no Trash.")
        case .keptAsNewFileForFormat:
            String(localized: "Saved as a new file: MacEase cannot write the original format.")
        case .originalKept:
            String(localized: "Both files kept: the original could not be moved to the Trash.")
        case .outputNameUnchanged:
            String(
                localized:
                    "Filename capitalization unchanged: renaming failed after saving.",
                comment: "Replacement succeeded before renaming failed"
            )
        case .metadataDropped:
            String(localized: "Metadata not kept: this output format cannot store it.")
        case .archiveFolderAttributesNotRestored:
            String(localized: "Some extracted folders use default permissions and modified times.")
        case .hdrProvenanceUnknown:
            String(localized: "The source is marked as HDR, but it’s unknown whether it was captured in HDR.")
        case .dolbyVisionRemoved:
            String(
                localized: "Dolby Vision dynamic metadata omitted.",
                comment: "Discloses Dolby Vision metadata loss")
        }
    }

    private static func archiveCompression(_ method: UInt16) -> String {
        switch method {
        case 9: String(localized: "Deflate64 compression")
        case 12: String(localized: "Bzip2 compression")
        case 93: String(localized: "Zstandard compression")
        case 95: String(localized: "XZ compression")
        case 98: String(localized: "PPMd compression")
        case 6: String(localized: "Implode compression")
        case 1: String(localized: "Shrink compression")
        case 2...5: String(localized: "Reduce compression")
        case 96: String(localized: "JPEG compression inside ZIP")
        case 97: String(localized: "WavPack compression inside ZIP")
        case 99: String(localized: "unreadable AES ZIP encryption metadata")
        default: String(localized: "an unsupported ZIP compression format")
        }
    }

    private static func archiveFeature(_ feature: ArchiveExtractionFeature) -> String {
        switch feature {
        case .splitVolumes: String(localized: "split archive volumes")
        case .zipCompression(let method): archiveCompression(method)
        case .zipStrongEncryption: String(localized: "PKWARE Strong Encryption")
        case .zipBackslashSeparators: String(localized: "Windows-style ZIP path separators")
        case .zipEncryptedLinks: String(localized: "encrypted symbolic links inside ZIP")
        case .zipLinkCompression(let method): String(localized: "symbolic links using \(archiveCompression(method))")
        }
    }

    private static func archiveInspectionLimit(_ limit: ArchiveInspectionLimit) -> String {
        switch limit {
        case .duration: String(localized: "the 10-second inspection time limit")
        case .entries: String(localized: "the 100,000-entry inspection limit")
        case .metadata: String(localized: "the 32 MiB name-metadata limit")
        case .depth: String(localized: "the 256-component path limit")
        case .volumes: String(localized: "the 10,000-volume inspection limit")
        case .linkTarget: String(localized: "the 64 KiB ZIP link-target limit")
        case .compressionLayers: String(localized: "the single outer compression layer limit")
        case .expansion(let bytes): String(localized: "the \(byteCount(bytes)) expanded-size inspection limit")
        }
    }

    private static func describe(_ reason: InvalidInput, file: String) -> String {
        switch reason {
        case .tooLarge(let limit):
            String(localized: "Couldn’t process “\(file)”: it exceeds \(byteCount(limit)). Choose a smaller file.")
        case .jsonSyntax(let line, let column):
            String(
                localized:
                    "Couldn’t read “\(file)”: invalid JSON at line \(line), column \(column). Correct the syntax, then retry."
            )
        case .jsonNotFlatArray(let path):
            String(
                localized:
                    "Couldn’t convert “\(file)”: \(path) is not a flat object array. Use an array of flat objects.")
        case .textEncodingUndetected:
            String(localized: "Couldn’t read “\(file)”: its text encoding is unknown. Save a UTF-8 copy, then retry.")
        case .unmappableCharacter(let line):
            String(
                localized:
                    "Couldn’t convert “\(file)”: line \(line) contains characters unsupported by Shift_JIS. Use UTF-8 or allow character replacement."
            )
        case .emptyInput:
            String(localized: "Couldn’t process “\(file)”: the file is empty. Choose a file with content.")
        case .imageNotAnimated:
            String(localized: "This operation needs an animated image with at least two frames.")
        case .noPages:
            String(localized: "Couldn’t process “\(file)”: no pages were selected. Select at least one page.")
        case .encrypted:
            String(localized: "Couldn’t process “\(file)”: it is password-protected. Unlock a copy before retrying.")
        case .pdfCopyingNotAllowed:
            String(localized: "“\(file)” does not allow copying. Ask the PDF owner for a copy with permission.")
        case .pdfPrintingNotAllowed:
            String(localized: "“\(file)” does not allow printing. Ask the PDF owner for a copy with permission.")
        case .unsupportedVideoPreset:
            String(
                localized:
                    "The video preset for “\(file)” is unsupported. Use MP4, MOV or M4V with H.264 or HEVC and AAC; WebM with VP9 and Opus; or MKV with H.264, HEVC or VP9 and AAC or Opus."
            )
        case .tooFewFiles(let minimum):
            String(localized: "Select at least \(minimum) files for this operation.")
        case .malformed(let detail):
            String(
                localized:
                    "Couldn’t process “\(file)”: \(detail.hasSuffix(".") ? String(detail.dropLast()) : detail). Check the input and settings, then retry."
            )
        case .passwordRequired:
            String(
                localized: "Couldn’t extract “\(file)”: a password is required. Enter the archive password."
            )
        case .wrongPassword:
            String(
                localized: "Couldn’t extract “\(file)”: the password is incorrect. Check the password, then retry."
            )
        case .unsafeArchivePath(let path):
            String(
                localized:
                    "Couldn’t extract “\(file)”: entry “\(path)” points outside its folder. Use an archive with safe relative paths."
            )
        case .archiveNameEncodingUnsupported:
            String(
                localized:
                    "Couldn’t extract “\(file)”: its file-name encoding is not supported with the current language preferences. Re-create it with UTF-8 file names or use an app that lets you choose the encoding. The original was not changed."
            )
        case .archiveNameInspectionLimit(let limit):
            String(
                localized:
                    "Couldn’t inspect “\(file)”: it reached \(archiveInspectionLimit(limit)). Use another archive app or create a smaller archive. The original was not changed."
            )
        case .archiveNameCollision(let first, let second):
            String(
                localized:
                    "Couldn’t extract “\(file)”: entries “\(first)” and “\(second)” have the same name on this disk. Re-create the archive with distinct file and folder names. The original was not changed."
            )
        case .wrappedZIPArchive:
            String(
                localized:
                    "ZIP archives wrapped in another compression format can’t be extracted. Decompress the outer layer first."
            )
        case .unsupportedArchive:
            String(localized: "This file isn’t a supported archive or compressed file.")
        case .archiveLegacyFeatureUnsupported(let feature):
            String(
                localized:
                    "Couldn’t extract “\(file)”: CP932 file names cannot be combined with \(archiveFeature(feature)). Re-create it as a single ZIP with UTF-8 file names and Deflate compression, or use another archive app. The original was not changed."
            )
        case .archiveExpandsTooMuch(let limit):
            String(
                localized:
                    "Couldn’t extract “\(file)”: expanded content exceeds \(byteCount(limit)). Use a smaller archive."
            )
        case .tooLong(let limit):
            String(
                localized:
                    "Couldn’t process “\(file)”: it exceeds this preset’s duration limit (\(Duration.seconds(limit).formatted(.time(pattern: .minuteSecond)))). Trim it or choose another preset."
            )
        case .multipleTracks:
            String(
                localized:
                    "Couldn’t process “\(file)”: only one audio and one video track are supported. Export a copy with those tracks in another app.",
                comment: "Replacement would discard additional tracks"
            )
        case .unpreservedStreams(let streams) where !streams.isEmpty:
            String(
                localized:
                    "Couldn’t process “\(file)”: it contains \(unpreservedStreams(streams)), which MacEase can’t carry over. Nothing was changed."
            )
        case .unpreservedStreams:
            String(
                localized:
                    "Couldn’t process “\(file)”: it contains content MacEase can’t carry over. Nothing was changed.")
        case .joinedImageTooLarge:
            String(localized: "The joined image exceeds the memory limit. Choose fewer or smaller images.")
        case .frameMemoryExceeded:
            String(
                localized:
                    "“\(file)” has more frame data than MacEase can hold in memory. Use fewer or smaller frames.",
                comment: "Limit protects available memory"
            )
        case .chainedStream:
            String(
                localized:
                    "Couldn’t read “\(file)”: chained Ogg streams are unsupported. Split the streams in another app before retrying."
            )
        case .unsupportedFileType:
            String(localized: "“\(file)” is not a regular file or folder. Select a regular file or folder.")
        case .invalidAnimationRange:
            String(
                localized: "Choose an animation range within “\(file)” and a supported frame rate.",
                comment: "Range must fit the source"
            )
        case .videoSegmentNotFound:
            String(localized: "The selected video segment no longer exists. Select another segment.")
        case .cannotReverseFreeze:
            String(localized: "A freeze frame cannot be reversed. Select a moving segment.")
        case .segmentAlreadyReversed:
            String(localized: "This segment is already reversed. Restore forward playback first.")
        case .invalidNumericParameter:
            String(localized: "Enter numbers within the supported range.")
        case .externalMediaReference:
            String(
                localized:
                    "This file refers to media in another file, so MacEase can’t open it. Export a self-contained copy in the app that made it."
            )
        }
    }

    private static func describe(_ capability: Capability) -> String {
        switch capability {
        case .appleIntelligence:
            String(localized: "Apple Intelligence is not available. Turn it on in System Settings.")
        case .speechAssets:
            String(
                localized: "Speech recognition for this language is not installed yet. Try again after it downloads.")
        case .translationModel:
            String(
                localized:
                    "The translation languages are not downloaded. Download them in System Settings > General > Language & Region."
            )
        case .textRecognition:
            String(
                localized:
                    "Couldn’t recognize text: recognition is unavailable on this Mac. Try another text recognition app."
            )
        }
    }

    private static func describe(_ location: PermissionLocation) -> String {
        switch location {
        case .desktop: String(localized: "the Desktop folder")
        case .documents: String(localized: "the Documents folder")
        case .downloads: String(localized: "the Downloads folder")
        case .removableVolume: String(localized: "removable volumes")
        case .networkVolume: String(localized: "network volumes")
        case .trash: String(localized: "the Trash (Full Disk Access)")
        case .other: String(localized: "this location")
        }
    }

    static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }
}

struct BatchSummary {
    let title: String
    let body: String
    let details: String

    init(
        _ outcome: BatchOutcome, fileNames: [String]? = nil, awaitingConsent questions: [Int: [UnpreservedStream]] = [:]
    ) {
        var succeeded = 0
        var skipped = 0
        var failed = 0
        var firstReason: String?
        var noteCount = 0
        var reasons: [String] = []
        func addReason(_ message: String) {
            if firstReason == nil { firstReason = message }
            reasons.append(message)
        }
        let names = fileNames?.count == outcome.inputs.count ? fileNames : nil
        for (index, (result, inputs)) in zip(outcome.outcomes, outcome.inputs).enumerated() {
            let file = names?[index] ?? inputs.first?.lastPathComponent ?? ""
            switch result {
            case .succeeded(_, let warnings):
                succeeded += 1
                noteCount += Set(warnings.map { UserMessages.describe($0) }).count
                reasons += warnings.map {
                    String(
                        localized: "“\(file)”: \(UserMessages.describe($0))", comment: "File warning in batch results")
                }
            case .skipped(let reason):
                skipped += 1
                addReason(UserMessages.describe(reason, file: file))
            case .failed(.renameGroupAborted):
                failed += 1
            case .failed(.cancelled):
                if outcome.details.indices.contains(index), outcome.details[index].pausedArchiveSessionID != nil {
                    addReason(String(localized: "Paused."))
                }
            case .failed(.invalidInput(.unpreservedStreams(let streams)))
            where outcome.operation == .folderDownloadMedia || questions[index] != nil:
                addReason(UserMessages.streamsStatement(file: file, streams: streams))
            case .failed(let error):
                failed += 1
                if outcome.operation == .folderDownloadMedia {
                    addReason(UserMessages.describeDownloadFailure(error, title: file))
                    continue
                }
                let message = UserMessages.describeResult(error, file: file)
                if firstReason == nil { firstReason = message }
                // Malformed-input text already carries its detail.
                let detail: String? =
                    switch error {
                    case .invalidInput(.malformed): nil
                    default: UserMessages.technicalDetail(error)
                    }
                reasons.append(
                    [UserMessages.describe(error, file: file), detail].compactMap { $0 }.joined(separator: " "))
            }
        }
        let operation = MenuStrings.operationName(outcome.operation)
        title =
            succeeded == 0 && failed > 0
            ? String(localized: "\(operation) failed", comment: "Notification title when every item failed")
            : operation
        var parts = [String(localized: "\(succeeded) done", comment: "Count of finished files")]
        if skipped > 0 { parts.append(String(localized: "\(skipped) skipped", comment: "Count of skipped files")) }
        if failed > 0 { parts.append(String(localized: "\(failed) failed", comment: "Count of failed files")) }
        if noteCount > 0 { parts.append(UserMessages.noteCount(noteCount)) }
        let historyNote =
            outcome.historyFailed
            ? String(localized: "Undo is unavailable because the history could not be saved.") : nil
        let counts =
            succeeded + skipped + failed == 0 && reasons.isEmpty && outcome.wasCancelled
            ? String(localized: "Cancelled.") : parts.formatted(.list(type: .and))
        body = ([counts] + [firstReason, historyNote].compactMap { $0 })
            .joined(separator: "\n")
        details = ([counts] + reasons + [historyNote, outcome.reportText].compactMap { $0 }).joined(separator: "\n")
    }
}
