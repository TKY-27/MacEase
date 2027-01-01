import Engine
import MenuCatalog
import XCTest

@testable import MacEase

@MainActor
final class SettingsArchiveTests: XCTestCase {
    func testPortableSettingsRoundTripWithoutTransferringPrivateState() throws {
        let source = SettingsStore(defaults: try makeIsolatedDefaults())
        let sourceDirectory = try makeTemporaryFolder()
        let targetDirectory = try makeTemporaryFolder()
        let url = sourceDirectory.appending(path: "settings.json")
        let marker = "private-fixture-value"
        source.settings.permanentDelete = true
        source.settings.outputMode = .replace
        source.settings.folder.renamePrefix = marker
        source.settings.text.jsonPinnedKeys = [marker]
        source.finderPreview.trustedFolders = ["/" + marker]
        source.finderPreview.fontSampleText = marker
        source.terminalApplicationURL = URL(filePath: "/" + marker)
        source.remember(marker, for: .folderDownloadMedia)
        source.finderPreview.wrapLines = false
        source.settings.image.jpegQuality = 73
        source.settings.video.frameRateSmooth = 48
        source.notificationsEnabled = false
        source.doubleRightClick = .option
        source.holdRightClick = .off
        source.finderGestures.doubleSpeed = .slow
        source.workflows = [SavedWorkflow(name: "For email")]
        source.enabledNewFileTemplates = [.plainText]
        try source.settings.menuValues.set(88, for: "image.resize/percent-75")
        source.hiddenEntries.insert("image.convert/png")
        let convert = MenuGroupID(rawValue: "image.convert")
        source.rearrangeMenu(.image) { $0.move([convert], to: .more) }
        var edited = try XCTUnwrap(PresetLibrary.bundledPresets.first)
        edited.name.en = "Edited name"
        try PresetLibrary(supportDirectory: sourceDirectory).save(edited)
        try SettingsArchive(store: source, supportDirectory: sourceDirectory).write(to: url)
        let json = try String(contentsOf: url, encoding: .utf8)
        XCTAssertFalse(json.contains(marker))
        XCTAssertFalse(json.contains("permanentDelete"))
        XCTAssertFalse(json.contains("trustedFolders"))

        let defaults = try makeIsolatedDefaults()
        let destination = SettingsStore(defaults: defaults)
        destination.finderPreview.trustedFolders = ["/destination-only"]
        destination.terminalApplicationURL = URL(filePath: "/local.app")
        destination.settings.folder.renamePrefix = "keep"
        destination.onboardingCompleted = true
        var modified = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        modified["permanentDelete"] = true
        modified["outputMode"] = "replace"
        modified["terminalApplicationURL"] = "file:///untrusted.app"
        modified["trustedFolders"] = ["/untrusted"]
        try JSONSerialization.data(withJSONObject: modified).write(to: url)
        try SettingsArchive.read(from: url).apply(to: destination, supportDirectory: targetDirectory)

        let restored = SettingsStore(defaults: defaults)
        XCTAssertFalse(restored.settings.permanentDelete)
        XCTAssertEqual(restored.settings.outputMode, .newFile)
        XCTAssertEqual(restored.settings.folder.renamePrefix, "keep")
        XCTAssertEqual(restored.finderPreview.trustedFolders, ["/destination-only"])
        XCTAssertEqual(restored.terminalApplicationURL.path, "/local.app")
        XCTAssertTrue(restored.onboardingCompleted)
        XCTAssertFalse(restored.finderPreview.wrapLines)
        XCTAssertEqual(restored.settings.image.jpegQuality, 73)
        XCTAssertEqual(restored.settings.video.frameRateSmooth, 48)
        XCTAssertFalse(restored.notificationsEnabled)
        XCTAssertEqual(restored.doubleRightClick, .option)
        XCTAssertEqual(restored.holdRightClick, .off)
        XCTAssertEqual(restored.finderGestures.doubleSpeed, .slow)
        XCTAssertEqual(restored.workflows.map(\.name), ["For email"])
        XCTAssertEqual(restored.enabledNewFileTemplates, [.plainText])
        XCTAssertEqual(restored.settings.menuValues.value(for: "image.resize/percent-75"), 88)
        XCTAssertTrue(restored.hiddenEntries.contains("image.convert/png"))
        XCTAssertEqual(restored.menuScope(.image).section(of: convert), .more)
        XCTAssertEqual(try PresetLibrary(supportDirectory: targetDirectory).overrides(), [edited])
    }

    func testEditorAndArchiveAgreeOnPortablePresetNames() throws {
        let directory = try makeTemporaryFolder()
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        let url = directory.appending(path: "export.json")
        let original = try XCTUnwrap(PresetLibrary.bundledPresets.first)
        var edited = original
        for name in ["SNS/Web", "SNS\\Web", "file:photo", "A\nB"] {
            edited.name.en = name
            XCTAssertNotNil(PresetValidation.nameProblem(in: edited))
        }
        for clear in [
            { $0.en = " " }, { $0.ja = " " }, { $0.zhHans = " " }, { $0.ko = " " },
        ] as [(inout LocalizedName) -> Void] {
            var unnamed = original
            clear(&unnamed.name)
            XCTAssertNotNil(PresetValidation.nameProblem(in: unnamed))
        }
        edited.name.en = "SNS/Web"
        try JSONEncoder().encode([edited]).write(to: directory.appending(path: PresetLibrary.fileName))
        XCTAssertThrowsError(try SettingsArchive(store: store, supportDirectory: directory).write(to: url)) { error in
            XCTAssertTrue(error.localizedDescription.contains(PresetSettingsView.name(of: original)))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    func testVideoPresetEditorAndArchiveAgreeOnFormatsAndLimits() throws {
        let directory = try makeTemporaryFolder()
        let library = PresetLibrary(supportDirectory: directory)
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        let url = directory.appending(path: "export.json")
        var preset = try XCTUnwrap(try library.preset(id: "discord"))
        preset.video?.maxWidth = 65_536
        XCTAssertTrue(PresetValidation.isValid(preset))
        try library.save(preset)
        try SettingsArchive(store: store, supportDirectory: directory).write(to: url)
        XCTAssertEqual(try SettingsArchive.read(from: url).presets, [preset])
        for (formats, width) in [(["mp4", "mp4"], 1920), (["mp4"], 65_537)] {
            preset.video?.formats = formats
            preset.video?.maxWidth = width
            XCTAssertFalse(PresetValidation.isValid(preset))
            XCTAssertThrowsError(try library.save(preset))
            try JSONEncoder().encode([preset]).write(to: directory.appending(path: PresetLibrary.fileName))
            let archive = try SettingsArchive(store: store, supportDirectory: directory)
            XCTAssertThrowsError(try archive.write(to: url))
            XCTAssertEqual(try SettingsArchive.read(from: url).presets.first?.video?.maxWidth, 65_536)
        }
    }

    func testImportRejectsUnknownImageFormatsBeforeApplyingAnySettings() throws {
        let directory = try makeTemporaryFolder()
        let source = SettingsStore(defaults: try makeIsolatedDefaults())
        let destination = SettingsStore(defaults: try makeIsolatedDefaults())
        source.notificationsEnabled = false
        let url = directory.appending(path: "settings.json")
        let library = PresetLibrary(supportDirectory: directory)
        var preset = try XCTUnwrap(try library.preset(id: "discord"))
        for key in [\PlatformPreset.image, \PlatformPreset.gif] {
            preset[keyPath: key]?.formats = ["jpeg", "unknown"]
            XCTAssertFalse(PresetValidation.problems(in: preset).isEmpty)
            XCTAssertThrowsError(try library.save(preset))
            try JSONEncoder().encode([preset]).write(to: directory.appending(path: PresetLibrary.fileName))
            let archive = try SettingsArchive(store: source, supportDirectory: directory)
            try JSONEncoder().encode(archive).write(to: url)
            XCTAssertThrowsError(try SettingsArchive.read(from: url)) { error in
                XCTAssertEqual(error.localizedDescription, CocoaError(.fileReadCorruptFile).localizedDescription)
            }
            XCTAssertThrowsError(try archive.apply(to: destination, supportDirectory: directory))
            XCTAssertTrue(destination.notificationsEnabled)
            preset[keyPath: key]?.formats = nil
        }
    }

    func testInvalidArchiveAndFailedPresetWriteLeaveSettingsUntouched() throws {
        let directory = try makeTemporaryFolder()
        let url = directory.appending(path: "settings.json")
        let source = SettingsStore(defaults: try makeIsolatedDefaults())
        source.notificationsEnabled = false
        var edited = try XCTUnwrap(PresetLibrary.bundledPresets.first)
        edited.name.en = "Changed"
        try PresetLibrary(supportDirectory: directory).save(edited)
        try SettingsArchive(store: source, supportDirectory: directory).write(to: url)
        let archive = try SettingsArchive.read(from: url)
        let destination = SettingsStore(defaults: try makeIsolatedDefaults())
        XCTAssertThrowsError(try archive.apply(to: destination, supportDirectory: url))
        XCTAssertTrue(destination.notificationsEnabled)
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        for (field, bad) in [
            ("version", 2), ("concurrencyLimit", -1), ("codeFontSize", 900), ("renameDigits", 0),
        ] {
            var object = original
            object[field] = bad
            try JSONSerialization.data(withJSONObject: object).write(to: url)
            XCTAssertThrowsError(try SettingsArchive.read(from: url), field)
        }
        for name in ["/Users/private/file", "https://example.org"] {
            var invalid = original
            let workflows = [SavedWorkflow(name: name)]
            invalid["workflows"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(workflows))
            try JSONSerialization.data(withJSONObject: invalid).write(to: url)
            XCTAssertThrowsError(try SettingsArchive.read(from: url))
        }
        var duplicate = original
        duplicate["presets"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([edited, edited]))
        try JSONSerialization.data(withJSONObject: duplicate).write(to: url)
        XCTAssertThrowsError(try SettingsArchive.read(from: url))
        var invalidPreset = original
        edited.image = MediaLimits()
        edited.image?.maxWidth = -1
        invalidPreset["presets"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode([edited]))
        try JSONSerialization.data(withJSONObject: invalidPreset).write(to: url)
        XCTAssertThrowsError(try SettingsArchive.read(from: url))
        XCTAssertTrue(destination.notificationsEnabled)
    }
}
