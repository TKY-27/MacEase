import Foundation
import Testing

@testable import MenuCatalog

@Suite struct CompactMenuTests {
    private func catalog(arrangement: MenuArrangement = MenuArrangement()) throws -> MenuFile {
        let file = MenuFile(
            token: "token", hostAvailable: true,
            visibleOperations: [.imageConvert, .anyChecksum, .anyBase64, .textEncoding],
            titles: MenuTitles(operation: { $0.rawValue }, preset: { _, preset in preset }, kind: { $0.rawValue }),
            hiddenEntries: ["image.convert/ico", "any.checksum/sha1"], arrangement: arrangement,
            moreTitle: "More", developerTitle: "Developer", moreFormatsTitle: "More")
        return try MenuFile(json: file.encoded())
    }

    @Test func developerToolsKeepOriginalEntryIndicesAndExplicitPlacement() throws {
        var arrangement = MenuArrangement()
        var scope = arrangement.resolved(.any)
        scope.move([MenuGroupID(rawValue: "any.base64")], to: .menu)
        arrangement.set(scope)
        let file = try catalog(arrangement: arrangement)
        let nodes = MenuLayout.tree(for: file, selection: [URL(filePath: "/source.txt")]).macEase
        guard case .submenu("any.base64", _) = try #require(nodes.first),
            case .submenu("More", let more) = try #require(nodes.last),
            case .submenu("Developer", let tools) = try #require(more.first),
            case .submenu("text.encoding", _) = try #require(tools.first),
            case .submenu("any.checksum", let hashes) = try #require(tools.last),
            case .action("sha256", let index) = try #require(hashes.first)
        else {
            Issue.record("Unexpected developer menu")
            return
        }
        #expect(file.entries[index].op == .anyChecksum)
        #expect(file.entries[index].preset == "sha256")
        #expect(hashes.count == 3)
    }

    @Test func lessCommonFormatsRemainReachableAndHonorHiddenLeaves() throws {
        let file = try catalog()
        let nodes = MenuLayout.tree(for: file, selection: [URL(filePath: "/source.png")]).macEase
        guard case .submenu("image.convert", let convert) = try #require(nodes.first),
            case .submenu("More", let formats) = try #require(convert.last)
        else {
            Issue.record("Expected More in Convert")
            return
        }
        let targets = formats.compactMap { node -> String? in
            guard case .action(_, let index) = node else { return nil }
            return file.entries[index].preset
        }
        #expect(targets == ["jxl", "tiff", "bmp", "tga", "icns"])
        #expect(!convert.contains { if case .action("png", _) = $0 { true } else { false } })
    }
}
