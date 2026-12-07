import Foundation
import Testing

@testable import MenuCatalog

@Suite struct FinderCommandMenuTests {
    private let titles = MenuTitles(operation: { $0.rawValue }, preset: { _, preset in preset }, kind: { $0.rawValue })
    private let commands: [HostCommand: String] = [
        .newFile: "New File", .copyPath: "Copy Path",
        .openTerminal: "Open Terminal Here",
    ]
    private let leaves: [HostCommand: [MenuCommandLeaf]] = [
        .newFile: ["txt", "md", "rtf", "docx"].map { MenuCommandLeaf(preset: $0, title: $0) },
        .copyPath: [
            MenuCommandLeaf(preset: "posix", title: "Copy Path"),
            MenuCommandLeaf(preset: "shellQuoted", title: "Copy Path for Terminal"),
        ],
    ]

    private func file(_ arrangement: MenuArrangement = MenuArrangement()) -> MenuFile {
        MenuFile(
            token: "token", hostAvailable: true, visibleOperations: [], titles: titles,
            arrangement: arrangement, commandTitles: commands, commandLeaves: leaves)
    }

    private func actions(_ nodes: [MenuNode]) -> [MenuCommandAction] {
        nodes.flatMap { node -> [MenuCommandAction] in
            switch node {
            case .command(let command, _, let preset): [MenuCommandAction(command: command, preset: preset)]
            case .submenu(_, let children): actions(children)
            case .action, .separator: []
            }
        }
    }

    @Test func requestPathsNormalizeIdempotentlyAcrossURLCoding() throws {
        let seed: UInt64 = 8003
        var random = SeededRandom(seed: seed)
        let parts = ["文", "a b", "?#&", "%2F", "é", ".hidden", "..extra", ".", "..", "\u{0}"]
        for index in 0..<128 {
            let label: Comment = "seed \(seed) case \(index)"
            let pathParts = (0..<Int.random(in: 1...6, using: &random)).map { _ in
                parts[Int.random(in: parts.indices, using: &random)]
            }
            let raw = "/" + pathParts.joined(separator: "//") + "/"
            if pathParts.contains(".") || pathParts.contains("..") || pathParts.contains("\u{0}") {
                #expect(RequestPath.normalized(raw) == nil, label)
                let url = try #require(
                    RunRequest(catalogVersion: "v", entryIndex: 1, token: "t", paths: [raw]).url(scheme: "test"), label)
                #expect(throws: RunRequestError.invalidPaths, label) { try RunRequest(url: url, scheme: "test") }
            } else {
                let path = try #require(RequestPath.normalized(raw), label)
                #expect(path == "/" + pathParts.joined(separator: "/"), label)
                #expect(RequestPath.normalized(path) == path, label)
                let request = RunRequest(catalogVersion: "v", entryIndex: 1, token: "t", paths: [path])
                let url = try #require(request.url(scheme: "test"), label)
                #expect(try RunRequest(url: url, scheme: "TEST") == request, label)
            }
        }
    }

    @Test func singleFolderOffersNewFileAndCopyPath() {
        let folder = URL(fileURLWithPath: "/work/", isDirectory: true)
        let tree = MenuLayout.tree(for: file(), selection: [folder])
        #expect(tree.finder.isEmpty)
        let shown = actions(tree.macEase)
        #expect(shown.filter { $0.command == .newFile }.map(\.preset) == ["txt", "md", "rtf", "docx"])
        #expect(shown.filter { $0.command == .copyPath }.count == 2)
    }

    @Test func filePackageAndMixedSelectionNeverOfferFolderCommands() {
        let selections: [[URL]] = [
            [URL(fileURLWithPath: "/work/a.txt")],
            [URL(fileURLWithPath: "/work/App.app/", isDirectory: true)],
            [URL(fileURLWithPath: "/work/a.txt"), URL(fileURLWithPath: "/work/folder/", isDirectory: true)],
            [URL(fileURLWithPath: "/work/a/", isDirectory: true), URL(fileURLWithPath: "/work/b/", isDirectory: true)],
        ]
        for selection in selections {
            let shown = actions(MenuLayout.tree(for: file(), selection: selection).macEase)
            #expect(!shown.contains { $0.command == .newFile })
            #expect(shown.contains(MenuCommandAction(command: .openTerminal)) == (selection.count == 1))
        }
        #expect(actions(MenuLayout.tree(for: file(), selection: []).macEase).isEmpty)
    }

    @Test func everyCommandCanMoveAndHideAsOneGroup() throws {
        for command in commands.keys {
            var arrangement = MenuArrangement()
            var scope = arrangement.resolved(.commands)
            let group = MenuGroupID(command)
            #expect(scope.section(of: group) == .menu)
            scope.move([group], to: .finder)
            arrangement.set(scope)
            let shown = actions(
                MenuLayout.tree(for: file(arrangement), selection: [URL(fileURLWithPath: "/work/", isDirectory: true)])
                    .finder)
            #expect(shown.contains { $0.command == command })
            scope.hide([group])
            arrangement.set(scope)
            let roundTrip = try JSONDecoder().decode(MenuArrangement.self, from: JSONEncoder().encode(arrangement))
            #expect(!file(roundTrip).commands.contains { $0.command == command })
        }
    }

    @Test func commandLeavesRoundTripAndBindVersionAndTags() throws {
        let original = file()
        #expect(try MenuFile(json: original.encoded()) == original)
        var builds = MenuBuilds(firstTag: 100)
        _ = builds.record(MenuFile(token: "token", hostAvailable: true, entries: [], kinds: [:]))
        let recorded = builds.record(original)
        let first = try #require(recorded)
        let action = MenuCommandAction(command: .newFile, preset: "docx")
        let tag = try #require(builds.commandTag(action, firstTag: first))
        let paths = ["/work/日本語 & # %/"]
        let request = try #require(builds.commandRequest(tag: tag, paths: paths))
        #expect(request.action == action)
        #expect(request.catalogVersion == original.catalogVersion)
        let url = try #require(request.url(scheme: "macease-test"))
        #expect(HostCommandRequest(url: url, scheme: "macease-test") == request)
        #expect(builds.request(tag: tag, paths: paths) == nil)
        for _ in 0..<MenuBuilds.retainedCount { _ = builds.record(original) }
        #expect(builds.commandRequest(tag: tag, paths: paths) == nil)
        for changesPreset in [false, true] {
            let changedRows = original.commands.map { row in
                MenuCommandItem(
                    group: row.group, title: row.title, placement: row.placement,
                    leaves: row.leaves?.map { leaf in
                        MenuCommandLeaf(
                            preset: changesPreset ? leaf.preset + "-changed" : leaf.preset,
                            title: changesPreset ? leaf.title : leaf.title + " changed")
                    })
            }
            let changed = MenuFile(
                token: original.token, hostAvailable: true, entries: original.entries,
                kinds: [:], commands: changedRows)
            #expect(changed.catalogVersion != original.catalogVersion)
        }
    }

    @Test(arguments: ["cut", "movehere"])
    func removedCommandRoutesAreRejected(host: String) throws {
        let url = try #require(URL(string: "macease-test://\(host)?t=a&v=v&path=/work"))
        #expect(HostCommandRequest(url: url, scheme: "macease-test") == nil)
    }

    @Test func malformedCommandSelectionAndDuplicateFieldsAreRejected() throws {
        for query in [
            "t=a&t=a&v=v&path=/a", "t=a&v=v&v=v&path=/a", "t=a&v=v&path=relative",
            "t=a&v=v&path", "t=a&v=v&path=%00/a", "t=a&v=v&path=/a&preset=txt&preset=md",
            "t=a&v=v&path=/tmp/work/symdir/.", "t=a&v=v&path=/tmp/work/symdir/..",
            "t=a&v=v&path=/tmp/./a", "t=a&v=v&path=/tmp/../a",
        ] {
            let url = try #require(URL(string: "macease-test://newfile?\(query)"))
            #expect(HostCommandRequest(url: url, scheme: "macease-test") == nil)
        }
        #expect(RequestPath.normalized("/tmp/work/symdir/") == "/tmp/work/symdir")
        #expect(RequestPath.normalized("/tmp/work/.hidden") == "/tmp/work/.hidden")
        #expect(RequestPath.normalized("/tmp/work/..double") == "/tmp/work/..double")
        #expect(RequestPath.normalized("/") == "/")
        #expect(RequestPath.normalized("/tmp/work/symdir/.") == nil)
        #expect(RequestPath.normalized("/tmp/work/symdir/..") == nil)
    }

    @Test func updateAndPreviewURLsMatchSpec33MinimalFormWithoutSelection() throws {
        let catalog = MenuFile(
            token: "tok123", hostAvailable: true, visibleOperations: [], titles: titles,
            commandTitles: [.update: "Update Available (v4.0.0)", .preview: "Show Finder Preview"])
        var builds = MenuBuilds(firstTag: 200)
        let recorded = builds.record(catalog)
        let first = try #require(recorded)
        for (command, expectedHost) in [(HostCommand.update, "update"), (.preview, "preview")] {
            let tag = try #require(builds.commandTag(MenuCommandAction(command: command), firstTag: first))
            var evaluatedPaths = false
            let built = builds.commandRequest(
                tag: tag,
                paths: {
                    evaluatedPaths = true
                    return ["/work/a.txt", "/work/b.txt"]
                }())
            let request = try #require(built)
            #expect(!evaluatedPaths)
            #expect(request.paths.isEmpty)
            let url = try #require(request.url(scheme: "macease-test"))
            #expect(url.absoluteString == "macease-test://\(expectedHost)?t=tok123")
            #expect(HostCommandRequest(url: url, scheme: "macease-test") == nil)
            let withExtra = try #require(
                URL(string: "macease-test://\(expectedHost.uppercased())?t=tok123&v=v&path=/tmp"))
            #expect(HostCommandRequest(url: withExtra, scheme: "macease-test") == nil)
        }
    }

    @Test func decodingLegacyMenuArrangementsDropsRemovedCommandsAndPreservesPlacements() throws {
        let uncustomized = try JSONDecoder().decode(
            MenuArrangement.self, from: Data(#"{"version":1,"scopes":{}}"#.utf8))
        #expect(!uncustomized.isCustomized(.commands))
        let uncustomizedScope = uncustomized.resolved(.commands)
        #expect(uncustomizedScope[.finder] == [MenuGroupID(rawValue: "folder.downloadMedia")])
        #expect(
            uncustomizedScope[.menu]
                == [
                    HostCommand.update, .preview, .newFile, .copyPath, .openTerminal,
                ].map(MenuGroupID.init))
        #expect(uncustomizedScope[.more].isEmpty)

        let customizedJSON = Data(
            #"{"version":1,"scopes":{"commands":{"finder":["command.preview","command.cut"],"menu":["command.update"],"more":["command.moveHere"],"hidden":["folder.downloadMedia"]}}}"#
                .utf8)
        let customized = try JSONDecoder().decode(MenuArrangement.self, from: customizedJSON)
        #expect(customized.isCustomized(.commands))
        let customizedScope = customized.resolved(.commands)
        #expect(customizedScope[.finder] == [MenuGroupID(.preview)])
        #expect(customizedScope[.menu] == [MenuGroupID(.update)])
        #expect(customizedScope[.hidden] == [MenuGroupID(rawValue: "folder.downloadMedia")])
        #expect(
            customizedScope[.more]
                == [HostCommand.newFile, .copyPath, .openTerminal].map(MenuGroupID.init))
    }
}
