public enum OperationID: String, Codable, CaseIterable, Sendable {
    case imageEdit = "image.edit"
    case imageEnhance = "image.enhance"
    case imageResize = "image.resize"
    case imageCompress = "image.compress"
    case imageConvert = "image.convert"
    case imageTraceSVG = "image.traceSVG"
    case imageHDRToSDR = "image.hdrToSDR"
    case imageRotate = "image.rotate"
    case imageFlip = "image.flip"
    case imageTrimBorders = "image.trimBorders"
    case imageBackground = "image.background"
    case imageBackdrop = "image.backdrop"
    case imageStripMetadata = "image.stripMetadata"
    case imageOCR = "image.ocr"
    case imageFrames = "image.frames"
    case imageToGIF = "image.toGIF"
    case imageToPDF = "image.toPDF"
    case imageIconSet = "image.iconSet"
    case imageAIRename = "image.aiRename"

    case videoResize = "video.resize"
    case videoEdit = "video.edit"
    case videoSpeed = "video.speed"
    case videoCompress = "video.compress"
    case videoRotate = "video.rotate"
    case videoFlip = "video.flip"
    case videoFPS = "video.fps"
    case videoRemoveAudio = "video.removeAudio"
    case videoConvert = "video.convert"
    case videoHDRToSDR = "video.hdrToSDR"
    case videoToGIF = "video.toGIF"
    case videoToAnimatedWebP = "video.toAnimatedWebP"
    case videoToAPNG = "video.toAPNG"
    case videoFrames = "video.frames"
    case videoThumbnail = "video.thumbnail"
    case videoExtractAudio = "video.extractAudio"
    case videoSubtitles = "video.subtitles"
    case videoBackground = "video.background"

    case audioConvert = "audio.convert"
    case audioSubtitles = "audio.subtitles"
    case audioCompress = "audio.compress"
    case audioNormalize = "audio.normalize"
    case audioTrim = "audio.trim"
    case audioEnhance = "audio.enhance"

    case folderRemoveDuplicates = "folder.removeDuplicates"
    case folderRemoveEmpty = "folder.removeEmpty"
    case folderTree = "folder.tree"
    case folderRename = "folder.rename"
    case folderAIRename = "folder.aiRename"
    case folderDownloadMedia = "folder.downloadMedia"
    case folderAnalyze = "folder.analyze"
    case folderCompress = "folder.compress"
    case folderOrganize = "folder.organize"
    case folderNewFile = "folder.newFile"

    case archiveExtract = "archive.extract"
    case archiveHatchExtract = "archive.hatchExtract"
    case archiveBrowse = "archive.browse"

    case pdfMerge = "pdf.merge"
    case pdfEditPages = "pdf.editPages"
    case pdfToImages = "pdf.toImages"
    case pdfToText = "pdf.toText"
    case pdfCompress = "pdf.compress"
    case pdfRotate = "pdf.rotate"
    case pdfExtractPages = "pdf.extractPages"
    case pdfSplit = "pdf.split"
    case pdfAIRename = "pdf.aiRename"
    case pdfPassword = "pdf.password"
    case pdfWatermark = "pdf.watermark"
    case pdfPageNumbers = "pdf.pageNumbers"

    case textEncoding = "text.encoding"
    case textCompare = "text.compare"
    case textLineEndings = "text.lineEndings"
    case textLines = "text.lines"
    case textConvert = "text.convert"
    case textJSON = "text.json"

    case documentConvert = "document.convert"
    case plistConvert = "plist.convert"

    case jarDecompile = "jar.decompile"

    case anyChecksum = "any.checksum"
    case anyBase64 = "any.base64"
    case anyCopyPath = "any.copyPath"
    case anyShare = "any.share"
    case anyFindRelated = "any.findRelated"
    case anyProtect = "any.protect"
    case filesFinish = "files.finish"

    public var kind: FileKind {
        switch rawValue.prefix(while: { $0 != "." }) {
        case "image": .image
        case "video": .video
        case "audio": .audio
        case "folder": .folder
        case "archive": .archive
        case "pdf": .pdf
        case "text": .text
        case "document": .document
        case "plist": .plist
        case "jar": .jar
        default: .any
        }
    }
}

public enum OperationRequirement: String, Codable, Sendable {
    case appleIntelligence
    case java
}

extension OperationID {
    public var presets: [String] {
        switch self {
        case .imageResize, .imageCompress, .imageConvert, .videoResize, .videoCompress,
            .videoThumbnail, .videoSubtitles, .audioSubtitles:
            presetGroups.flatMap { $0 }
        case .imageRotate, .videoRotate: ["right-90", "left-90", "180"]
        case .imageFlip, .videoFlip: ["horizontal", "vertical"]
        case .imageBackground: ["remove", "green", "blue", "color", "blur", "color-key"]
        case .imageBackdrop: ["light", "dark", "blue", "sand"]
        case .imageStripMetadata: ["all", "gps", "settings"]
        case .imageOCR: ["copy", "save", "show"]
        case .imageIconSet: ["icns", "appiconset", "ico"]
        case .imageToGIF: ["10", "5", "1"]
        case .videoFPS: ["24", "30", "60"]
        case .videoSpeed: ["0.5", "0.75", "1.25", "1.5", "2", "4"]
        case .videoConvert: ["mp4", "mov", "m4v", "mkv", "webm", "avi", "flv"]
        case .videoToGIF: ["settings", "x"]
        case .videoFrames: ["1s", "5s", "10s"]
        case .videoToAnimatedWebP: ["settings"]
        case .videoToAPNG: ["settings"]
        case .videoExtractAudio, .audioConvert: audioFormatPresets
        case .videoBackground: ["remove", "green", "blue", "color", "blur"]
        case .audioCompress: ["192", "128", "96", "64"]
        case .audioNormalize: ["lufs-14", "lufs-16", "lufs-23"]
        case .folderTree: ["copy", "txt", "md"]
        case .folderCompress: ["zip", "7z", "tar", "tar.gz"]
        case .pdfToImages: ["png", "jpeg", "tiff"]
        case .pdfRotate: ["right-90", "left-90", "180"]
        case .pdfPageNumbers: ["bottom-center", "bottom-right"]
        case .textEncoding: ["utf-8", "utf-8-bom", "utf-16", "shift-jis"]
        case .textLineEndings: ["lf", "crlf"]
        case .textLines: ["sort", "dedupe", "remove-empty", "trim"]
        case .textConvert:
            [
                "csv-json", "csv-xml", "csv-html", "csv-md", "json-csv", "json-xml", "xml-json", "ini-json",
                "ini-xml", "html-pdf", "html-txt", "json-plist-xml", "json-plist-binary", "json-yaml", "json-toml",
                "yaml-json", "toml-json", "md-html", "md-pdf", "srt-vtt", "vtt-srt", "txt",
            ]
        case .documentConvert: ["pdf", "txt"]
        case .plistConvert: ["json"]
        case .textJSON: ["pretty", "minify", "sort"]
        case .anyChecksum: ["sha256", "md5", "sha1", "sha512"]
        case .anyBase64: ["encode", "decode"]
        default: []
        }
    }

    private var audioFormatPresets: [String] {
        switch self {
        case .audioConvert:
            ["mp3", "m4a-aac", "m4a-alac", "aac", "wav", "aiff", "flac", "ogg", "opus", "caf-pcm", "caf-alac"]
        default: ["original", "m4a", "m4a-alac", "mp3", "aac", "wav", "aiff", "flac", "ogg", "opus"]
        }
    }

    public static let extraAnglePreset = "extra-angle"

    /// Includes Custom Size and the extra angle.
    public var menuPresetIDs: [String] {
        let extra = self == .imageRotate || self == .videoRotate ? [Self.extraAnglePreset] : []
        return presetGroups.flatMap { $0 } + extra + (offersCustom ? [MenuEntry.customPreset] : [])
    }

    public var menuEntryKeys: [String] {
        switch self {
        case .folderNewFile, .anyCopyPath: []
        default: menuPresetIDs.isEmpty ? [menuEntryKey("")] : menuPresetIDs.map(menuEntryKey)
        }
    }

    public func menuEntryKey(_ preset: String) -> String {
        "\(rawValue)/\(preset)"
    }

    public var offersCustom: Bool {
        switch self {
        case .imageResize, .videoResize, .videoSpeed, .imageCompress, .videoCompress, .audioCompress: true
        default: false
        }
    }

    public var presetGroups: [[String]] {
        switch self {
        case .imageResize:
            [
                ["percent-75", "percent-50", "percent-25"],
                ["long-3840", "long-2560", "long-1920", "long-1080", "long-720", "long-480", "long-360"],
            ]
        case .imageCompress:
            [["discord", "x", "instagram", "email", "web"], ["quality-high", "quality-medium", "quality-low"]]
        case .imageConvert:
            [
                ["png", "jpeg", "heic", "webp", "avif", "jxl"], ["gif", "tiff", "bmp", "tga"],
                ["ico", "icns", "svg", "pdf"],
            ]
        case .videoResize:
            [["percent-50"], ["2160p", "1080p", "720p", "480p", "360p"]]
        case .videoCompress:
            [
                ["discord", "x", "instagram", "line", "email"], ["mb-10", "mb-25", "mb-50", "mb-100"],
                ["quality-high", "quality-medium", "quality-low"],
            ]
        case .videoThumbnail: [["first", "middle"], ["choose-frame"]]
        case .videoSubtitles, .audioSubtitles: [["srt", "vtt", "txt"], ["translated-srt"]]
        default: presets.isEmpty ? [] : [presets]
        }
    }

    public var maximumSelection: Int? {
        switch self {
        case .audioTrim, .pdfExtractPages, .pdfEditPages, .pdfPassword, .imageTraceSVG,
            .archiveBrowse, .folderDownloadMedia, .folderNewFile, .imageEnhance, .audioEnhance,
            .anyFindRelated, .anyProtect:
            1
        case .textCompare: 2
        case .anyShare: 20
        default: nil
        }
    }

    public static let menuOrder: [OperationID] = [
        .imageEdit, .imageConvert, .imageHDRToSDR, .imageCompress, .imageResize, .imageEnhance,
        .imageRotate, .imageFlip, .imageBackground, .imageBackdrop,
        .imageOCR, .imageToPDF, .imageToGIF, .imageIconSet, .imageFrames, .imageTraceSVG, .imageTrimBorders,
        .imageStripMetadata,
        .imageAIRename,
        .videoEdit, .videoConvert, .videoToGIF, .videoToAnimatedWebP, .videoToAPNG, .videoHDRToSDR,
        .videoCompress, .videoResize, .videoRotate, .videoFlip, .videoSpeed, .videoRemoveAudio,
        .videoFPS, .videoBackground, .videoThumbnail, .videoFrames, .videoExtractAudio, .videoSubtitles,
        .audioTrim, .audioEnhance, .audioConvert, .audioCompress, .audioNormalize, .audioSubtitles,
        .pdfEditPages, .pdfMerge, .pdfToImages, .pdfToText, .pdfCompress, .pdfRotate, .pdfExtractPages, .pdfSplit,
        .pdfAIRename, .pdfPassword, .pdfWatermark, .pdfPageNumbers,
        .documentConvert, .textConvert, .textEncoding, .textLineEndings, .textLines, .textCompare, .textJSON,
        .plistConvert,
        .folderDownloadMedia, .folderOrganize, .folderCompress, .folderRename, .folderTree, .folderAnalyze,
        .folderRemoveDuplicates,
        .folderRemoveEmpty, .folderAIRename, .archiveHatchExtract, .archiveExtract, .archiveBrowse,
        .jarDecompile, .filesFinish, .anyShare, .anyFindRelated, .anyProtect, .anyChecksum, .anyBase64,
    ]

    public var requirement: OperationRequirement? {
        switch self {
        case .imageAIRename, .folderAIRename, .pdfAIRename:
            .appleIntelligence
        case .jarDecompile: .java
        default: nil
        }
    }

    public var minimumSelection: Int {
        switch self {
        case .pdfMerge, .imageToGIF, .textCompare: 2
        default: 1
        }
    }
}

extension OperationID {
    public var menuGroupOperation: OperationID {
        switch self {
        case .imageFlip: .imageRotate
        case .imageHDRToSDR: .imageConvert
        case .videoFlip: .videoRotate
        case .videoToGIF, .videoToAnimatedWebP, .videoToAPNG, .videoHDRToSDR: .videoConvert
        default: self
        }
    }

    public func menuGroupID(preset: String?) -> String {
        self == .textJSON ? "\(rawValue)/\(preset ?? "")" : menuGroupOperation.rawValue
    }

    static let primaryMenuOrder: [OperationID] = [
        .imageEdit, .imageConvert, .imageCompress, .imageResize, .imageRotate, .imageBackground, .imageOCR,
        .videoEdit, .videoConvert, .videoCompress, .videoResize, .videoExtractAudio, .videoThumbnail, .videoSubtitles,
        .audioTrim, .audioEnhance, .audioConvert, .audioCompress, .audioNormalize, .audioSubtitles,
        .pdfEditPages, .pdfMerge, .pdfToImages, .pdfToText, .pdfCompress, .pdfRotate, .pdfExtractPages, .pdfSplit,
        .textConvert, .textJSON, .documentConvert, .plistConvert,
        .folderCompress, .folderRename, .folderOrganize, .folderAnalyze, .folderRemoveDuplicates, .folderRemoveEmpty,
        .archiveHatchExtract, .archiveExtract, .archiveBrowse,
    ]

    public var defaultMenuPlacement: MenuPlacement {
        Self.primaryMenuOrder.contains(menuGroupOperation) ? .primary : .more
    }
}
