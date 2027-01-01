import Engine
import XCTest

@testable import MacEase

@MainActor
final class SettingsSidebarTests: XCTestCase {
    func testSidebarGroupsIntegrationFileKindsAutomationAndMaintenance() {
        XCTAssertEqual(
            SettingsPage.sidebarSections,
            [
                [.general, .finderMenu, .finderWindows, .folderAccess],
                [.images, .video, .audio, .text, .folders, .intelligence],
                [.organization, .workflows],
                [.advanced, .about],
            ])
    }

    func testSearchFindsSettingsBeyondPageTitlesAndPreservesSections() {
        XCTAssertEqual(SettingsPage.sections(matching: "  "), SettingsPage.sidebarSections)
        XCTAssertEqual(SettingsPage.sections(matching: "右クリック"), [[.finderWindows]])
        XCTAssertEqual(SettingsPage.sections(matching: "right CLICK"), [[.finderWindows]])
        XCTAssertEqual(SettingsPage.sections(matching: "IMPORT"), [[.advanced]])
        XCTAssertEqual(SettingsPage.sections(matching: "preset"), [[.finderMenu]])
        XCTAssertEqual(SettingsPage.menuScope(matching: "Base64"), .any)
        XCTAssertEqual(SettingsPage.menuScope(matching: "文字コード"), .text)
        for query in ["右键", "环形", "无障碍", "辅助功能", "오른쪽 클릭", "손쉬운 사용"] {
            XCTAssertEqual(SettingsPage.sections(matching: query), [[.finderWindows]], query)
        }
        for query in ["导入", "가져오기"] { XCTAssertEqual(SettingsPage.sections(matching: query), [[.advanced]], query) }
        for query in ["校验和", "체크섬"] { XCTAssertEqual(SettingsPage.menuScope(matching: query), .any, query) }
        for query in ["文本编码", "텍스트 인코딩"] { XCTAssertEqual(SettingsPage.menuScope(matching: query), .text, query) }
        XCTAssertEqual(SettingsPage.sections(matching: "no-matching-setting"), [])
    }

    func testMenuSearchUsesEditedValuesAndOpensTheirScope() throws {
        var settings = Settings()
        try settings.menuValues.set(900, for: "video.resize/1080p")
        settings.video.frameRateFilm = 25
        settings.audio.loudnessTarget = -18
        XCTAssertEqual(SettingsPage.sections(matching: "900p", settings: settings), [[.finderMenu]])
        XCTAssertEqual(SettingsPage.menuScope(matching: "900p", settings: settings), .video)
        XCTAssertEqual(SettingsPage.sections(matching: "1080p", settings: settings), [])
        XCTAssertEqual(SettingsPage.menuScope(matching: "25 fps", settings: settings), .video)
        XCTAssertEqual(SettingsPage.menuScope(matching: "18 LUFS", settings: settings), .audio)
        XCTAssertNil(SettingsPage.menuScope(matching: "24", settings: settings))
        XCTAssertNil(SettingsPage.menuScope(matching: "lufs-14", settings: settings))
    }

    func testEveryPageIsReachableExactlyOnceInEnumOrder() {
        XCTAssertEqual(SettingsPage.sidebarSections.flatMap(\.self), SettingsPage.allCases)
        XCTAssertEqual(Set(SettingsPage.allCases.map(\.title)).count, SettingsPage.allCases.count)
        XCTAssertEqual(SettingsPage.text.title, String(localized: "Text & PDF", comment: "Settings page"))
    }

    func testMenuSearchRespectsDisplayedAnglesAndWholePlatformSizes() throws {
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.settings.extraRotationDegrees = 37
        XCTAssertNil(SettingsPage.menuScope(matching: "37°", settings: store.menuSettings))
        store.settings.extraRotationEnabled = true
        var presets = store.settings.platformPresets
        let discord = try XCTUnwrap(presets.firstIndex { $0.id == "discord" })
        presets[discord].image?.maxBytes = 37_000_000
        presets[discord].video?.maxBytes = 47_000_000
        store.menuPresets = presets
        var settings = store.menuSettings
        XCTAssertEqual(SettingsPage.menuScope(matching: "37°", settings: settings), .image)
        XCTAssertEqual(SettingsPage.menuScope(matching: "37 MB", settings: settings), .image)
        XCTAssertEqual(SettingsPage.menuScope(matching: "47mb", settings: settings), .video)
        XCTAssertNil(SettingsPage.menuScope(matching: "7 MB", settings: settings))
        XCTAssertNil(SettingsPage.menuScope(matching: "7°", settings: settings))
        settings.extraRotationDegrees = 37.7
        XCTAssertNil(SettingsPage.menuScope(matching: "7°", settings: settings))
    }
}
