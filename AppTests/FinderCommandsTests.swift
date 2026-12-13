import AppKit
import Engine
import MenuCatalog
import XCTest

@testable import MacEase

@MainActor
final class FinderCommandsTests: XCTestCase {
    private struct Fixture {
        let root: URL
        let defaults: UserDefaults
        let settings: SettingsStore
        let jobs: JobCenter
        let pasteboard: NSPasteboard
    }

    private func fixture() throws -> Fixture {
        let root = try makeTemporaryFolder()
        let defaults = try makeIsolatedDefaults()
        let settings = SettingsStore(defaults: defaults)
        settings.notificationsEnabled = false
        let engine = try JobEngine(supportDirectory: root.appending(path: "support"), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        let pasteboard = NSPasteboard(name: NSPasteboard.Name(root.lastPathComponent))
        addTeardownBlock { pasteboard.releaseGlobally() }
        return Fixture(root: root, defaults: defaults, settings: settings, jobs: jobs, pasteboard: pasteboard)
    }

    private func request(_ command: HostCommand, _ urls: [URL], preset: String? = nil) -> HostCommandRequest {
        HostCommandRequest(
            action: MenuCommandAction(command: command, preset: preset),
            catalogVersion: "version", token: "token", paths: urls.map(\.path))
    }

    private func source(_ name: String, in root: URL) throws -> URL {
        let url = root.appending(path: name)
        try Data("original".utf8).write(to: url)
        return url
    }

    private func folder(_ name: String, in root: URL) throws -> URL {
        let url = root.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testHistoricalFileMoveDisplaysLocalizedTitle() throws {
        let json = """
            {"id":"00000000-0000-0000-0000-000000000001","operation":"files.move","date":0,"items":[],"undone":false}
            """
        let record = try JSONDecoder().decode(BatchRecord.self, from: Data(json.utf8))
        XCTAssertEqual(MenuStrings.operationName(record), "Move Items")
        let japanese = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
        XCTAssertEqual(japanese.localizedString(forKey: "menu.op.files.move", value: nil, table: nil), "項目を移動")
    }

    func testRetiredOperationsDisplayTheirFormerTitles() throws {
        let japanese = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
        let icon = """
            {"id":"\(UUID())","operation":"image.iconSet","date":0,"items":[],"undone":false}
            """
        XCTAssertEqual(
            MenuStrings.operationName(try JSONDecoder().decode(BatchRecord.self, from: Data(icon.utf8))), "Make Icon")
        XCTAssertEqual(japanese.localizedString(forKey: "menu.op.image.iconSet", value: nil, table: nil), "アイコンを作成")
        for (operation, title, translation) in [
            ("image.traceSVG", "Trace to SVG", "SVGにトレース"),
            ("files.finish", "Finish With Recipe", "レシピで仕上げる"),
            ("jar.decompile", "Decompile JAR", "JARを逆コンパイル"),
        ] {
            let json = """
                {"id":"\(UUID())","operation":"\(operation)","date":0,"items":[],"undone":false}
                """
            let record = try JSONDecoder().decode(BatchRecord.self, from: Data(json.utf8))
            XCTAssertEqual(MenuStrings.operationName(record), title)
            XCTAssertEqual(japanese.localizedString(forKey: title, value: nil, table: nil), translation)
        }
    }

    func testSettingsPersistTemplatesAndTerminalAndResetToDefaults() throws {
        let fixture = try fixture()
        XCTAssertEqual(fixture.settings.enabledNewFileTemplates, Set(NewFileTemplate.BuiltIn.allCases))
        XCTAssertEqual(fixture.settings.terminalApplicationURL.path, "/System/Applications/Utilities/Terminal.app")
        fixture.settings.enabledNewFileTemplates = [.markdown, .wordDocument]
        fixture.settings.terminalApplicationURL = URL(fileURLWithPath: "/Applications/Custom Terminal.app")
        let reloaded = SettingsStore(defaults: fixture.defaults)
        XCTAssertEqual(reloaded.enabledNewFileTemplates, [.markdown, .wordDocument])
        XCTAssertEqual(reloaded.terminalApplicationURL.path, "/Applications/Custom Terminal.app")
        reloaded.resetAll()
        XCTAssertEqual(reloaded.enabledNewFileTemplates, Set(NewFileTemplate.BuiltIn.allCases))
        XCTAssertEqual(reloaded.terminalApplicationURL, SettingsStore.defaultTerminalApplicationURL)
    }

    func testTerminalChoicesListEachDetectedAppOnceAndReportAMissingSavedApp() throws {
        let fixture = try fixture()
        let iTerm = fixture.root.appending(path: "iTerm.app", directoryHint: .isDirectory)
        let executableFolder = iTerm.appending(path: "Contents/MacOS")
        try FileManager.default.createDirectory(at: executableFolder, withIntermediateDirectories: true)
        let executable = executableFolder.appending(path: "iTerm")
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let bundleProperties = ["CFBundleExecutable": "iTerm", "CFBundleIdentifier": "test.iTerm"]
        try PropertyListSerialization.data(fromPropertyList: bundleProperties, format: .xml, options: 0)
            .write(to: iTerm.appending(path: "Contents/Info.plist"))
        var asked: [String] = []
        let locate: (String) -> URL? = { identifier in
            asked.append(identifier)
            return switch identifier {
            case "com.apple.Terminal": URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app/")
            case "com.googlecode.iterm2": iTerm
            default: nil
            }
        }

        let standard = TerminalApplications(saved: SettingsStore.defaultTerminalApplicationURL, locate: locate)
        XCTAssertEqual(asked, TerminalApplications.bundleIdentifiers)
        XCTAssertEqual(standard.choices.map(\.path), [SettingsStore.defaultTerminalApplicationURL.path, iTerm.path])
        XCTAssertNil(standard.missing)

        fixture.settings.terminalApplicationURL = iTerm
        let reloaded = SettingsStore(defaults: fixture.defaults)
        XCTAssertEqual(reloaded.terminalApplicationURL, iTerm, "the choice persists")
        try FileManager.default.removeItem(at: iTerm)
        let missing = TerminalApplications(saved: reloaded.terminalApplicationURL, locate: locate)
        XCTAssertEqual(missing.choices.map(\.path), [SettingsStore.defaultTerminalApplicationURL.path, iTerm.path])
        XCTAssertEqual(missing.missing, iTerm, "a deleted app is reported, not hidden")
        XCTAssertEqual(TerminalApplications.name(of: iTerm), "iTerm")

        let custom = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        let other = TerminalApplications(saved: custom, locate: locate)
        XCTAssertEqual(other.choices.last, custom, "an app chosen with Other… stays listed")
        XCTAssertNil(other.missing)
    }

    func testTerminalChoicesExcludeDetectedAppsThatCannotBeOpened() throws {
        let fixture = try fixture()
        let unavailable = fixture.root.appending(path: "Unavailable.app")
        let choices = TerminalApplications(saved: SettingsStore.defaultTerminalApplicationURL) { identifier in
            identifier == "com.googlecode.iterm2" ? unavailable : nil
        }
        XCTAssertEqual(choices.choices.map(\.path), [SettingsStore.defaultTerminalApplicationURL.path])
        XCTAssertNil(choices.missing)
    }

    func testOpenWithUsesTheSameMacOSTermInItsMissingApplicationMessage() throws {
        let japanese = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
        XCTAssertEqual(japanese.localizedString(forKey: "Open with", value: nil, table: nil), "このアプリケーションで開く")
        XCTAssertEqual(
            japanese.localizedString(
                forKey: "“%@” can’t be found. Choose another application.", value: nil, table: nil),
            "“%@”が見つかりません。別のアプリケーションを選択してください。")
        XCTAssertEqual(
            japanese.localizedString(
                forKey:
                    "Applies to subtitles, chapters and similar content in new files. Replacing an original always asks.",
                value: nil, table: nil),
            "新しいファイルの字幕やチャプターなどに適用されます。元のファイルを置き換える場合は必ず確認します。")
    }

    func testTurningOffEveryTemplateRemovesNewFileFromThePublishedMenu() throws {
        let fixture = try fixture()
        let configuration = HostConfiguration(
            urlScheme: "macease-test", supportDirectory: fixture.root.appending(path: "menu"))
        func newFile() throws -> MenuCommandItem? {
            let menu = try MenuFileWriter(configuration: configuration).write(
                visibleOperations: [], hiddenEntries: [], settings: fixture.settings.settings,
                newFileTemplates: fixture.settings.enabledNewFileTemplates)
            XCTAssertEqual(try MenuFile(json: Data(contentsOf: configuration.menuFile)), menu)
            return menu.commands.first { $0.command == .newFile }
        }
        var changes = 0
        fixture.settings.onChange = { changes += 1 }
        fixture.settings.enabledNewFileTemplates.remove(.richText)
        XCTAssertEqual(try newFile()?.leaves?.map(\.preset), ["txt", "md", "docx"])
        fixture.settings.enabledNewFileTemplates = []
        XCTAssertNil(try newFile(), "New File leaves the menu instead of opening an empty submenu")
        XCTAssertEqual(changes, 2, "each toggle republishes the menu")
        fixture.settings.enabledNewFileTemplates.insert(.markdown)
        XCTAssertEqual(try newFile()?.leaves?.map(\.preset), ["md"])
    }

    func testNewFilesUseEngineHistoryAndRevealOnlyCreatedOutputs() async throws {
        let fixture = try fixture()
        var revealed: [[URL]] = []
        let commands = FinderCommands(
            jobs: fixture.jobs, settings: fixture.settings, pasteboard: fixture.pasteboard,
            reveal: { revealed.append($0) }, openTerminal: { _, _ in XCTFail("Unexpected terminal") })
        defer { commands.prepareForTermination() }
        let destination = try folder("new-files", in: fixture.root)
        for template in NewFileTemplate.BuiltIn.allCases {
            let execution = try await commands.execute(request(.newFile, [destination], preset: template.rawValue))
            let outcome = try XCTUnwrap(execution)
            XCTAssertEqual(outcome.operation, .folderNewFile)
            XCTAssertNotNil(outcome.record)
            let output = try XCTUnwrap(revealed.last?.first)
            XCTAssertEqual(output.deletingPathExtension().lastPathComponent, "Untitled")
            XCTAssertEqual(output.pathExtension, template.rawValue)
            XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        }
        XCTAssertEqual(revealed.count, 4)
        let japanese = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
        XCTAssertEqual(japanese.localizedString(forKey: "Untitled", value: nil, table: nil), "名称未設定")
        let records = await fixture.jobs.engine.history.records
        XCTAssertEqual(records.count, 4)
        fixture.settings.enabledNewFileTemplates = []
        do {
            try await commands.execute(request(.newFile, [destination], preset: "txt"))
            XCTFail("Disabled template accepted")
        } catch FinderCommands.Failure.invalidTemplate {}
        XCTAssertEqual(revealed.count, 4)
    }

    func testCopyPathWritesShellQuotedPathsAndRejectsPresets() async throws {
        let fixture = try fixture()
        let commands = FinderCommands(jobs: fixture.jobs, settings: fixture.settings, pasteboard: fixture.pasteboard)
        defer { commands.prepareForTermination() }
        let first = try source("a b.txt", in: fixture.root)
        let second = try source("quote's.txt", in: fixture.root)
        XCTAssertTrue(fixture.pasteboard.setString("previous", forType: .string))
        try await commands.execute(request(.copyPath, [first, second]))
        XCTAssertEqual(
            fixture.pasteboard.string(forType: .string),
            "'" + first.path + "' '" + second.path.replacingOccurrences(of: "'", with: "'\\''") + "'")
        try await commands.execute(request(.copyPath, [fixture.root]))
        XCTAssertEqual(fixture.pasteboard.string(forType: .string), FinderPaths.shellQuoted(fixture.root.path))
        do {
            try await commands.execute(request(.copyPath, [fixture.root], preset: "posix"))
            XCTFail("Unexpected preset accepted")
        } catch FinderCommands.Failure.invalidSelection {}
    }

    func testTerminalResolvesFolderFileAndPackageWithoutLaunchingAnyApp() async throws {
        let fixture = try fixture()
        var opened: [(URL, URL)] = []
        let commands = FinderCommands(
            jobs: fixture.jobs, settings: fixture.settings, pasteboard: fixture.pasteboard,
            openTerminal: { opened.append(($0, $1)) })
        let directory = try folder("directory", in: fixture.root)
        let file = try source("a.txt", in: directory)
        let package = try folder("Example.app", in: directory)
        for selected in [directory, file, package] {
            try await commands.execute(request(.openTerminal, [selected]))
            XCTAssertEqual(opened.last?.0.path, directory.path)
            XCTAssertEqual(opened.last?.1, SettingsStore.defaultTerminalApplicationURL)
        }
        fixture.settings.terminalApplicationURL = fixture.root.appending(path: "Missing.app")
        do {
            try await commands.execute(request(.openTerminal, [directory]))
            XCTFail("Missing application accepted")
        } catch FinderCommands.Failure.missingTerminal(let application) {
            XCTAssertEqual(application, fixture.settings.terminalApplicationURL)
            XCTAssertTrue(
                FinderCommands.Failure.missingTerminal(application).localizedDescription.contains(application.path))
        }
        XCTAssertEqual(opened.count, 3)
    }

    func testNewFileRejectsFilesPackagesAndMultipleFolders() async throws {
        let fixture = try fixture()
        let commands = FinderCommands(
            jobs: fixture.jobs, settings: fixture.settings, pasteboard: fixture.pasteboard,
            reveal: { _ in XCTFail("Unexpected reveal") })
        let file = try source("a.txt", in: fixture.root)
        let package = try folder("Example.app", in: fixture.root)
        for selection in [[file], [package], [fixture.root, fixture.root]] {
            do {
                try await commands.execute(request(.newFile, selection, preset: "txt"))
                XCTFail("Invalid destination accepted")
            } catch FinderCommands.Failure.invalidFolder {}
        }
    }

    func testSymlinkAndDotComponentsAreRefusedForFolderAndTerminalCommands() async throws {
        let fixture = try fixture()
        let work = try folder("work", in: fixture.root)
        let target = try folder("target", in: fixture.root)
        let symdir = work.appending(path: "symdir")
        try FileManager.default.createSymbolicLink(at: symdir, withDestinationURL: target)

        var opened: [URL] = []
        let commands = FinderCommands(
            jobs: fixture.jobs, settings: fixture.settings, pasteboard: fixture.pasteboard,
            reveal: { _ in XCTFail("Unexpected reveal") }, openTerminal: { folder, _ in opened.append(folder) })
        defer { commands.prepareForTermination() }

        for path in [symdir.path + "/.", symdir.path + "/..", symdir.path + "/", symdir.path] {
            let newFileRequest = HostCommandRequest(
                action: MenuCommandAction(command: .newFile, preset: "txt"),
                catalogVersion: "v", token: "t", paths: [path])
            do {
                try await commands.execute(newFileRequest)
                XCTFail("New File accepted \(path)")
            } catch FinderCommands.Failure.invalidSelection, FinderCommands.Failure.invalidFolder {}

        }
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: target.path).isEmpty)

        for dotPath in [symdir.path + "/.", symdir.path + "/.."] {
            let terminalRequest = HostCommandRequest(
                action: MenuCommandAction(command: .openTerminal),
                catalogVersion: "v", token: "t", paths: [dotPath])
            do {
                try await commands.execute(terminalRequest)
                XCTFail("Open Terminal accepted \(dotPath)")
            } catch FinderCommands.Failure.invalidSelection {}
        }
        XCTAssertTrue(opened.isEmpty)

        for symlinkPath in [symdir.path + "/", symdir.path] {
            let terminalRequest = HostCommandRequest(
                action: MenuCommandAction(command: .openTerminal),
                catalogVersion: "v", token: "t", paths: [symlinkPath])
            try await commands.execute(terminalRequest)
            XCTAssertEqual(opened.last?.path, work.path)
            XCTAssertNotEqual(opened.last?.path, target.path)
        }
    }

    func testErrorWordingCoversMissingItemsAndDisabledTemplate() async throws {
        let fixture = try fixture()
        let commands = FinderCommands(
            jobs: fixture.jobs, settings: fixture.settings, pasteboard: fixture.pasteboard,
            openTerminal: { _, _ in XCTFail("Unexpected terminal") })
        defer { commands.prepareForTermination() }
        let deletedFolder = fixture.root.appending(path: "gone-folder", directoryHint: .isDirectory)
        let deletedFile = fixture.root.appending(path: "gone-file.txt")
        let requests = [
            request(.newFile, [deletedFolder], preset: "txt"),
            request(.openTerminal, [deletedFile]),
        ]
        for (req, name) in zip(requests, ["gone-folder", "gone-file.txt"]) {
            do {
                try await commands.execute(req)
                XCTFail("Missing input accepted")
            } catch let error as FinderCommands.Failure {
                XCTAssertEqual(error, .itemFailed(.retryInputMissing, file: name))
                XCTAssertTrue(error.localizedDescription.contains(name))
            }
        }

        let key =
            "This New File template is no longer enabled. Enable it in Settings > Finder Menu > Commands > New File > Options."
        for (language, fragment) in [
            ("en", "Settings > Finder Menu > Commands > New File > Options"),
            ("ja", "「設定」>「Finderメニュー」>「コマンド」>「新規ファイル」>「オプション」"),
        ] {
            let path = try XCTUnwrap(Bundle.main.path(forResource: language, ofType: "lproj"))
            let bundle = try XCTUnwrap(Bundle(path: path))
            let localized = bundle.localizedString(forKey: key, value: nil, table: nil)
            XCTAssertTrue(localized.contains(fragment), "\(language) missing \(fragment): \(localized)")
            XCTAssertFalse(localized.contains("!"))
        }
    }

    func testSettingsStoreHandlesEmptyTerminalAndGuardsOnChange() throws {
        let fixture = try fixture()
        fixture.defaults.set("", forKey: "finderCommands.terminalApplication")
        let emptyReloaded = SettingsStore(defaults: fixture.defaults)
        XCTAssertEqual(emptyReloaded.terminalApplicationURL, SettingsStore.defaultTerminalApplicationURL)

        fixture.defaults.set("relative/Terminal.app", forKey: "finderCommands.terminalApplication")
        let relativeReloaded = SettingsStore(defaults: fixture.defaults)
        XCTAssertEqual(relativeReloaded.terminalApplicationURL, SettingsStore.defaultTerminalApplicationURL)

        var changes = 0
        emptyReloaded.onChange = { changes += 1 }
        emptyReloaded.terminalApplicationURL = SettingsStore.defaultTerminalApplicationURL
        emptyReloaded.terminalApplicationURL = URL(fileURLWithPath: "/Applications/Other.app")
        XCTAssertEqual(changes, 0)

        emptyReloaded.enabledNewFileTemplates = Set(NewFileTemplate.BuiltIn.allCases)
        XCTAssertEqual(changes, 0)
        emptyReloaded.enabledNewFileTemplates = [.plainText]
        XCTAssertEqual(changes, 1)
        emptyReloaded.enabledNewFileTemplates = [.plainText]
        XCTAssertEqual(changes, 1)
    }
}
