import Engine
import Foundation
import MenuCatalog
import Speech

/// Titles follow the app's language setting.
enum MenuStrings {
    static func operation(_ op: OperationID) -> String {
        switch op {
        case .folderNewFile: String(localized: "menu.op.folder.newFile", defaultValue: "New File")
        case .anyCopyPath: String(localized: "menu.op.any.copyPath", defaultValue: "Copy Path")
        case .imageEdit: String(localized: "menu.op.image.edit", defaultValue: "Edit Photo…")
        case .imageEnhance: String(localized: "menu.op.image.enhance", defaultValue: "Upscale Photo…")
        case .audioEnhance: String(localized: "menu.op.audio.enhance", defaultValue: "Enhance Audio…")
        case .anyShare: String(localized: "menu.op.any.share", defaultValue: "Share with QR Code…")
        case .anyFindRelated: String(localized: "menu.op.any.findRelated", defaultValue: "Find Related Files…")
        case .anyProtect: String(localized: "menu.op.any.protect", defaultValue: "Encrypt or Decrypt…")
        case .videoEdit: String(localized: "menu.op.video.edit", defaultValue: "Edit Video…")
        case .folderDownloadMedia: String(localized: "menu.op.folder.downloadMedia", defaultValue: "yt-dlp…")
        case .folderOrganize: String(localized: "menu.op.folder.organize", defaultValue: "Organize…")
        case .pdfEditPages: String(localized: "menu.op.pdf.editPages", defaultValue: "Edit Pages…")
        case .pdfPassword:
            String(localized: "menu.op.pdf.password", defaultValue: "Add or Remove Password…")
        case .pdfWatermark: String(localized: "menu.op.pdf.watermark", defaultValue: "Watermark…")
        case .pdfPageNumbers: String(localized: "menu.op.pdf.pageNumbers", defaultValue: "Page Numbers")
        case .videoSpeed: String(localized: "menu.op.video.speed", defaultValue: "Playback Speed")
        case .archiveHatchExtract:
            String(localized: "menu.op.archive.hatchExtract", defaultValue: "Extract with HatchZip")
        case .archiveBrowse:
            String(localized: "menu.op.archive.browse", defaultValue: "Browse Contents…")
        case .imageHDRToSDR:
            String(localized: "menu.op.image.hdrToSDR", defaultValue: "SDR")
        case .videoHDRToSDR:
            String(localized: "menu.op.video.hdrToSDR", defaultValue: "SDR")
        case .audioSubtitles:
            String(localized: "menu.op.audio.subtitles", defaultValue: "Subtitles")
        case .documentConvert:
            String(localized: "menu.op.document.convert", defaultValue: "Convert")
        case .plistConvert:
            String(localized: "menu.op.plist.convert", defaultValue: "Convert")
        default: lookup("menu.op.\(op.rawValue)")
        }
    }

    /// Outside the menu, titles drop their ellipsis.
    static func operationName(_ op: OperationID) -> String {
        let title = operation(op)
        for ellipsis in ["…", "..."] where title.hasSuffix(ellipsis) { return String(title.dropLast(ellipsis.count)) }
        return title
    }

    static func operationName(_ record: BatchRecord) -> String {
        if let operation = record.operation { return operationName(operation) }
        return switch record.legacyOperation {
        case BatchRecord.legacyFilesMove: String(localized: "menu.op.files.move", defaultValue: "Move Items")
        case BatchRecord.legacyTextEdit: String(localized: "Edit Text")
        case BatchRecord.legacyTraceSVG: String(localized: "Trace to SVG")
        case BatchRecord.legacyFinish: String(localized: "Finish With Recipe")
        case BatchRecord.legacyJARDecompile: String(localized: "Decompile JAR")
        case BatchRecord.legacyIconSet: String(localized: "menu.op.image.iconSet", defaultValue: "Create Icon")
        default: String(localized: "Operation")
        }
    }

    // Titles replace unreliable Finder Sync checkmarks.
    static func previewTitle(open: Bool) -> String {
        open ? String(localized: "Hide Finder Preview") : String(localized: "Show Finder Preview")
    }

    static func command(_ command: HostCommand) -> String {
        switch command {
        case .update: String(localized: "Update Available")
        case .preview: String(localized: "Finder Preview")
        case .newFile: String(localized: "New File")
        case .copyPath: String(localized: "Copy Path")
        case .openTerminal: String(localized: "Open Terminal Here")
        }
    }

    static func newFileTitle(_ template: NewFileTemplate.BuiltIn) -> String {
        switch template {
        case .plainText: String(localized: "Text")
        case .markdown: String(localized: "Markdown")
        case .richText: String(localized: "Rich Text")
        case .wordDocument: String(localized: "Word")
        }
    }

    static func preset(_ op: OperationID, _ preset: String) -> String {
        if op == .videoSpeed {
            if preset == MenuEntry.customPreset { return String(localized: "Custom Speed…") }
            return "\(preset)×"
        }
        if preset == MenuEntry.customPreset {
            return String(localized: "menu.preset.custom-size", defaultValue: "Custom Size…")
        }
        switch (op, preset) {
        case (.videoExtractAudio, "original"):
            return String(localized: "Extract Original Audio")
        case (.videoExtractAudio, "mp3"):
            return String(localized: "MP3 (Lossy Conversion)")
        case (.videoExtractAudio, "m4a"):
            return String(localized: "menu.preset.video.extractAudio.m4a-aac", defaultValue: "M4A (AAC)")
        case (.videoExtractAudio, "m4a-alac"):
            return String(localized: "menu.preset.video.extractAudio.m4a-alac", defaultValue: "M4A (ALAC)")
        case (.audioConvert, "caf-pcm"):
            return String(localized: "menu.preset.audio.convert.caf-pcm", defaultValue: "CAF (PCM)")
        case (.audioConvert, "caf-alac"):
            return String(localized: "menu.preset.audio.convert.caf-alac", defaultValue: "CAF (ALAC)")
        case (.imageConvert, "tga"):
            return String(localized: "menu.preset.image.convert.tga", defaultValue: "TGA")
        case (.pdfToImages, "tiff"):
            return String(localized: "menu.preset.pdf.toImages.tiff", defaultValue: "TIFF")
        case (.pdfPageNumbers, "bottom-center"):
            return String(localized: "menu.preset.pdf.pageNumbers.bottom-center", defaultValue: "Bottom Center")
        case (.pdfPageNumbers, "bottom-right"):
            return String(localized: "menu.preset.pdf.pageNumbers.bottom-right", defaultValue: "Bottom Right")
        case (.documentConvert, "pdf"), (.textConvert, "html-pdf"), (.textConvert, "md-pdf"):
            return String(localized: "menu.preset.document.convert.pdf", defaultValue: "PDF")
        case (.documentConvert, "png"): return "PNG"
        case (.documentConvert, "jpg"): return "JPEG"
        case (.documentConvert, "svg"): return "SVG"
        case (.documentConvert, "tsv"): return "TSV"
        case (.documentConvert, "txt"):
            return String(localized: "menu.preset.document.convert.txt", defaultValue: "TXT")
        case (.textConvert, "html-txt"):
            return String(localized: "menu.preset.text.convert.html-txt", defaultValue: "TXT (Rendered)")
        case (.textConvert, "json-plist-xml"):
            return String(localized: "menu.preset.text.convert.json-plist-xml", defaultValue: "Property List (XML)")
        case (.textConvert, "json-plist-binary"):
            return String(
                localized: "menu.preset.text.convert.json-plist-binary", defaultValue: "Property List (Binary)")
        case (.textConvert, "srt-vtt"):
            return String(localized: "menu.preset.text.convert.srt-vtt", defaultValue: "WebVTT")
        case (.textConvert, "vtt-srt"):
            return String(localized: "menu.preset.text.convert.vtt-srt", defaultValue: "SRT")
        case (.plistConvert, "json"):
            return String(localized: "menu.preset.plist.convert.json", defaultValue: "JSON")
        case (.audioSubtitles, "srt"):
            return String(localized: "menu.preset.audio.subtitles.srt", defaultValue: "SRT")
        case (.audioSubtitles, "vtt"):
            return String(localized: "menu.preset.audio.subtitles.vtt", defaultValue: "WebVTT")
        case (.audioSubtitles, "txt"):
            return String(localized: "menu.preset.audio.subtitles.txt", defaultValue: "Plain Text")
        case (.audioSubtitles, "translated-srt"):
            return String(localized: "menu.preset.audio.subtitles.translated-srt", defaultValue: "Translated SRT")
        case (.videoThumbnail, "choose-frame"):
            return String(localized: "menu.preset.video.thumbnail.choose-frame", defaultValue: "Choose Frame…")
        case (.videoToGIF, "settings"):
            return String(localized: "menu.preset.video.toGIF.settings", defaultValue: "GIF")
        case (.videoToGIF, "x"):
            return String(localized: "menu.preset.video.toGIF.x-export", defaultValue: "GIF for X (15 MB)")
        case (.videoToAnimatedWebP, "settings"):
            return String(localized: "menu.preset.video.toAnimatedWebP.settings", defaultValue: "Animated WebP")
        case (.videoToAPNG, "settings"):
            return String(localized: "menu.preset.video.toAPNG.settings", defaultValue: "APNG")
        case (.imageFlip, "horizontal"), (.videoFlip, "horizontal"):
            return String(localized: "menu.preset.flip.horizontal", defaultValue: "Flip Horizontal")
        case (.imageFlip, "vertical"), (.videoFlip, "vertical"):
            return String(localized: "menu.preset.flip.vertical", defaultValue: "Flip Vertical")
        case (.textConvert, "txt"):
            return String(localized: "menu.preset.text.convert.target.txt", defaultValue: "TXT")
        case (.textConvert, "csv-json"), (.textConvert, "xml-json"), (.textConvert, "ini-json"),
            (.textConvert, "yaml-json"), (.textConvert, "toml-json"):
            return String(localized: "menu.preset.text.convert.target.json", defaultValue: "JSON")
        case (.documentConvert, "csv"), (.textConvert, "json-csv"):
            return String(localized: "menu.preset.text.convert.target.csv", defaultValue: "CSV")
        case (.textConvert, "csv-xml"), (.textConvert, "json-xml"), (.textConvert, "ini-xml"):
            return String(localized: "menu.preset.text.convert.target.xml", defaultValue: "XML")
        case (.documentConvert, "html"), (.textConvert, "csv-html"), (.textConvert, "md-html"):
            return String(localized: "menu.preset.text.convert.target.html", defaultValue: "HTML")
        case (.documentConvert, "md"), (.textConvert, "csv-md"):
            return String(localized: "menu.preset.text.convert.target.markdown", defaultValue: "Markdown")
        case (.textConvert, "json-yaml"):
            return String(localized: "menu.preset.text.convert.target.yaml", defaultValue: "YAML")
        case (.textConvert, "json-toml"):
            return String(localized: "menu.preset.text.convert.target.toml", defaultValue: "TOML")
        case (.anyChecksum, "sha1"): return "SHA-1"
        case (.anyChecksum, "sha512"): return "SHA-512"
        default: break
        }
        return lookup("menu.preset.\(op.rawValue).\(preset)")
    }

    static func titles(settings: Settings) -> MenuTitles {
        MenuTitles(
            operation: { op in
                if op == .folderRemoveDuplicates, settings.folder.duplicateKeepPolicy != .ask {
                    return operationName(op)
                }
                return operation(op)
            },
            preset: { op, presetID in
                preset(op, presetID, settings: settings)
            }, kind: kind, speechAvailable: SpeechTranscriber.isAvailable, tgaAvailable: ImageFormat.supportsTGA)
    }

    private static let editableSlots = Set(MenuValues.slots.map(\.id))

    static func hasEditableValue(_ op: OperationID, _ preset: String) -> Bool {
        op == .videoFPS || op == .audioNormalize || preset == OperationID.extraAnglePreset
            || editableSlots.contains(op.menuEntryKey(preset))
    }

    static func contains(_ term: String, in label: String) -> Bool {
        let startsWithNumber = term.first?.isNumber == true
        let endsWithNumber = term.last?.isNumber == true
        guard startsWithNumber || endsWithNumber else { return label.localizedStandardContains(term) }
        let endsWithUnit = startsWithNumber && term.last?.isLetter == true
        func continuesNumber(_ adjacent: Character?, _ next: @autoclosure () -> Character?) -> Bool {
            adjacent?.isNumber == true || ((adjacent == "." || adjacent == ",") && next()?.isNumber == true)
        }
        var remaining = label[...]
        while let match = remaining.localizedStandardRange(of: term) {
            let prefix = label[..<match.lowerBound]
            let suffix = label[match.upperBound...]
            if !(startsWithNumber && continuesNumber(prefix.last, prefix.dropLast().last))
                && !(endsWithNumber && continuesNumber(suffix.first, suffix.dropFirst().first))
                && !(endsWithUnit && suffix.first?.isLetter == true)
            {
                return true
            }
            remaining = suffix
        }
        return false
    }

    static func preset(_ op: OperationID, _ presetID: String, settings: Settings) -> String {
        let slotID = op.menuEntryKey(presetID)
        if let slot = MenuValues.slots.first(where: { $0.id == slotID }),
            let value = settings.menuValues.value(for: slotID)
        {
            if slot.defaultValue == value { return preset(op, presetID) }
            switch slot.unit {
            case .percent: return String(format: String(localized: "%lld%%"), value)
            case .pixels:
                if op == .imageResize {
                    return String(format: String(localized: "Long Edge %lld px"), value)
                }
                return String(format: String(localized: "%lldp"), value)
            case .megabytes: return String(format: String(localized: "%lld MB"), value)
            }
        }
        if presetID == "extra-angle" {
            return String(
                localized: "menu.preset.rotate.extra-angle",
                defaultValue: "\(settings.extraRotationDegrees.formatted(.number.grouping(.never)))°")
        }
        if op == .videoFPS, let rate = frameRates(settings)[presetID] {
            return String(
                format: String(localized: "menu.preset.video.fps.value", defaultValue: "%lld fps"), rate)
        }
        if op == .audioNormalize, let loudness = loudnessTargets(settings)[presetID] {
            return String(
                localized: "menu.preset.audio.normalize.value",
                defaultValue: "\(loudness.formatted(.number.grouping(.never))) LUFS")
        }
        if op == .imageCompress || op == .videoCompress,
            let platform = settings.platformPresets.first(where: { $0.id == presetID })
        {
            let language = Bundle.main.preferredLocalizations.first
            let original = PresetLibrary.bundledPresets.first { $0.id == presetID }?.name
            let edited = platform.name.localized(languageCode: language)
            // Unedited names keep menu wording (Instagram Reels).
            let name = edited == original?.localized(languageCode: language) ? preset(op, presetID) : edited
            let limits = op == .imageCompress ? platform.image : platform.video
            guard let bytes = limits?.maxBytes else { return name }
            let megabytes = (Double(bytes) / bytesPerMegabyte).formatted(.number.grouping(.never))
            return String(localized: "menu.preset.platform-size", defaultValue: "\(name) (\(megabytes) MB)")
        }
        return preset(op, presetID)
    }

    private static let bytesPerMegabyte = 1_000_000.0

    static func frameRates(_ settings: Settings) -> [String: Int] {
        [
            "24": settings.video.frameRateFilm, "30": settings.video.frameRateStandard,
            "60": settings.video.frameRateSmooth,
        ]
    }

    static func loudnessTargets(_ settings: Settings) -> [String: Double] {
        [
            "lufs-14": settings.audio.loudnessTarget, "lufs-16": settings.audio.loudnessStreaming,
            "lufs-23": settings.audio.loudnessBroadcast,
        ]
    }

    static func kind(_ kind: FileKind) -> String {
        switch kind {
        case .document: String(localized: "menu.kind.document", defaultValue: "Documents")
        case .plist: String(localized: "menu.kind.plist", defaultValue: "Property Lists")
        default: lookup("menu.kind.\(kind.rawValue)")
        }
    }

    private static func lookup(_ key: String) -> String {
        let value = String(localized: String.LocalizationValue(key))
        assert(value != key, "Missing localization for \(key)")
        return value
    }
}
