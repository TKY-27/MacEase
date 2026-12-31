import Engine
import Foundation
import MenuCatalog

/// Only portable preferences cross this boundary.
struct SettingsArchive: Codable, Sendable {
    private static let byteLimit = 1_048_576
    let version: Int
    let menu: MenuArrangement
    let hiddenEntries: Set<String>
    let menuValues: MenuValues
    let extraRotationEnabled: Bool
    let extraRotationDegrees: Double
    let templates: Set<NewFileTemplate.BuiltIn>
    let presets: [PlatformPreset]
    let workflows: [SavedWorkflow]
    let gestures: FinderGestureSettings
    let doubleRightClick: FinderMenuTrigger
    let holdRightClick: FinderMenuTrigger
    let previewEnabled: Bool
    let storageBarEnabled: Bool
    let disabledPreviewKinds: Set<FinderPreviewFileType>
    let codeFontSize: Int
    let wrapLines: Bool
    let notificationsEnabled: Bool
    let showsStatusItem: Bool
    let showsRecentOperations: Bool
    let language: SettingsStore.Language
    let concurrencyLimit: Int
    let image: ImageSettings
    let video: VideoSettings
    let audio: AudioSettings
    let renameStart: Int
    let renameStep: Int
    let renameDigits: Int
    let treeFoldersOnly: Bool
    let pdfImageDPI: Int
    let pdfImageLayout: PDFImageLayout
    let jsonIndent: JSONIndent
    let keySortScope: KeySortScope
    let csvTypeInference: Bool
    let ocrOutput: TextOutput
    let subtitleFormat: SubtitleFormat

    @MainActor init(store: SettingsStore, supportDirectory: URL) throws {
        let settings = store.settings
        version = 1
        menu = Self.resolvedMenu(store.menuArrangement)
        hiddenEntries = store.hiddenEntries.intersection(Self.knownEntries)
        menuValues = settings.menuValues
        extraRotationEnabled = settings.extraRotationEnabled
        extraRotationDegrees = settings.extraRotationDegrees
        templates = store.enabledNewFileTemplates
        presets = try PresetLibrary(supportDirectory: supportDirectory).overrides()
        workflows = store.workflows
        gestures = store.finderGestures
        doubleRightClick = store.doubleRightClick
        holdRightClick = store.holdRightClick
        previewEnabled = store.finderPreviewEnabled
        storageBarEnabled = store.finderStorageBarEnabled
        disabledPreviewKinds = store.finderPreview.disabledKinds
        codeFontSize = store.finderPreview.codeFontSize
        wrapLines = store.finderPreview.wrapLines
        notificationsEnabled = store.notificationsEnabled
        showsStatusItem = store.showsStatusItem
        showsRecentOperations = store.showsRecentOperations
        language = store.language
        concurrencyLimit = settings.concurrencyLimit
        image = settings.image
        video = settings.video
        audio = settings.audio
        renameStart = settings.folder.renameStart
        renameStep = settings.folder.renameStep
        renameDigits = settings.folder.renameDigits
        treeFoldersOnly = settings.folder.treeFoldersOnly
        pdfImageDPI = settings.text.pdfImageDPI
        pdfImageLayout = settings.text.pdfImageLayout
        jsonIndent = settings.text.jsonIndent
        keySortScope = settings.text.keySortScope
        csvTypeInference = settings.text.csvTypeInference
        ocrOutput = settings.intelligence.ocrOutput
        subtitleFormat = settings.intelligence.subtitleFormat
    }

    private static let knownEntries = Set(OperationID.menuOrder.flatMap(\.menuEntryKeys))

    private static func resolvedMenu(_ arrangement: MenuArrangement) -> MenuArrangement {
        var result = MenuArrangement()
        for scope in MenuScope.allCases { result.set(arrangement.resolved(scope)) }
        return result
    }

    @MainActor func write(to url: URL) throws {
        try validate(exporting: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let bytes = try encoder.encode(self)
        guard bytes.count <= Self.byteLimit else { throw POSIXError(.EFBIG) }
        try PrivateFile.write(bytes, to: url)
    }

    @MainActor static func read(from url: URL) throws -> Self {
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard properties.isRegularFile == true, let size = properties.fileSize, size <= byteLimit else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let file = try FileHandle(forReadingFrom: url)
        defer { file.closeFile() }
        guard let bytes = try file.read(upToCount: byteLimit + 1), bytes.count == size else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let archive = try JSONDecoder().decode(Self.self, from: bytes)
        try archive.validate()
        return archive
    }

    @MainActor private func validate(exporting: Bool = false) throws {
        guard version == 1, menu == Self.resolvedMenu(menu), hiddenEntries.isSubset(of: Self.knownEntries),
            menuValues.overrides.keys.allSatisfy({ menuValues.value(for: $0) != nil }),
            Settings.extraRotationRange.contains(extraRotationDegrees),
            FinderPreviewSettings.codeFontSizeRange.contains(codeFontSize),
            (0...1024).contains(concurrencyLimit), SavedWorkflow.isValid(workflows),
            Set(presets.map(\.id)).count == presets.count,
            FolderSettingsView.renameStartRange.contains(renameStart),
            FolderSettingsView.renameStepRange.contains(renameStep),
            FolderSettingsView.renameDigitRange.contains(renameDigits),
            TextSettingsView.pdfDPIRange.contains(pdfImageDPI), validMedia
        else { throw CocoaError(.fileReadCorruptFile) }
        for preset in presets {
            guard let original = PresetLibrary.bundledPresets.first(where: { $0.id == preset.id }) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            guard PresetValidation.isValid(preset) else {
                guard exporting else { throw CocoaError(.fileReadCorruptFile) }
                let name = PresetSettingsView.name(of: original)
                let message = String(localized: "Check the “\(name)” preset before exporting settings.")
                throw CocoaError(.fileReadCorruptFile, userInfo: [NSLocalizedDescriptionKey: message])
            }
        }
    }

    @MainActor private var validMedia: Bool {
        let qualities = [image.jpegQuality, image.heicQuality, image.webpQuality, image.avifQuality, image.jxlQuality]
        let rates = [video.frameRateFilm, video.frameRateStandard, video.frameRateSmooth]
        let loudness = [audio.loudnessTarget, audio.loudnessStreaming, audio.loudnessBroadcast]
        return qualities.allSatisfy((0...100).contains)
            && ImageSettingsView.toleranceRange.contains(image.colorKeyTolerance)
            && ImageSettingsView.blurRadiusRange.contains(image.backgroundBlurRadius)
            && ImageSettingsView.svgColorRange.contains(image.svgColors)
            && rates.allSatisfy(VideoSettings.frameRateRange.contains)
            && VideoSettingsView.gifWidthRange.contains(video.gifWidth)
            && VideoSettingsView.gifFrameRateRange.contains(video.gifFrameRate)
            && VideoSettingsView.gifColorRange.contains(video.gifColors)
            && VideoSettings.animationTimeRange.contains(video.gifStartSeconds)
            && VideoSettings.animationTimeRange.contains(video.gifEndSeconds)
            && (video.gifEndSeconds == 0 || video.gifEndSeconds > video.gifStartSeconds)
            && AudioSettingsView.mp3Bitrates.contains(audio.mp3Bitrate)
            && AudioSettingsView.aacBitrates.contains(audio.aacBitrate)
            && AudioSettingsView.opusBitrates.contains(audio.opusBitrate)
            && AudioSettingsView.vorbisBitrates.contains(audio.vorbisBitrate)
            && AudioSettingsView.vbrQualities.contains(audio.mp3VBRQuality)
            && (audio.extractedAudioBitrate.map(AudioSettingsView.extractionBitrates.contains) ?? true)
            && loudness.allSatisfy(AudioSettings.loudnessRange.contains)
    }

    @MainActor func apply(to store: SettingsStore, supportDirectory: URL) throws {
        try validate()
        let library = PresetLibrary(supportDirectory: supportDirectory)
        if try library.overrides() != presets {
            try JSONEncoder().encode(presets).write(
                to: supportDirectory.appending(path: PresetLibrary.fileName), options: .atomic)
        }
        var settings = store.settings
        settings.menuValues = menuValues
        settings.extraRotationEnabled = extraRotationEnabled
        settings.extraRotationDegrees = extraRotationDegrees
        settings.concurrencyLimit = concurrencyLimit
        settings.image = image
        settings.video = video
        settings.audio = audio
        settings.folder.renameStart = renameStart
        settings.folder.renameStep = renameStep
        settings.folder.renameDigits = renameDigits
        settings.folder.treeFoldersOnly = treeFoldersOnly
        settings.text.pdfImageDPI = pdfImageDPI
        settings.text.pdfImageLayout = pdfImageLayout
        settings.text.jsonIndent = jsonIndent
        settings.text.keySortScope = keySortScope
        settings.text.csvTypeInference = csvTypeInference
        settings.intelligence.ocrOutput = ocrOutput
        settings.intelligence.subtitleFormat = subtitleFormat
        store.settings = settings
        store.replaceMenu(arrangement: menu, hidden: hiddenEntries)
        store.enabledNewFileTemplates = templates
        store.workflows = workflows
        store.finderGestures = gestures
        store.doubleRightClick = doubleRightClick
        store.holdRightClick = holdRightClick
        store.finderPreviewEnabled = previewEnabled
        store.finderStorageBarEnabled = storageBarEnabled
        store.finderPreview.disabledKinds = disabledPreviewKinds
        store.finderPreview.codeFontSize = codeFontSize
        store.finderPreview.wrapLines = wrapLines
        store.notificationsEnabled = notificationsEnabled
        store.showsStatusItem = showsStatusItem
        store.showsRecentOperations = showsRecentOperations
        store.language = language
        store.onChange?()
    }
}
