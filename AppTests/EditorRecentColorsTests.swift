import Engine
import XCTest

@testable import MacEase

@MainActor
final class EditorRecentColorsTests: XCTestCase {
    private func red(_ value: Double) -> MarkColor { MarkColor(red: value, green: 0, blue: 0) }

    func testRecentColorsKeepTheLastEightNewestFirstWithoutRepeats() {
        let recents = RecentMarkColors()
        for step in 0..<10 { recents.use(red(Double(step) / 10)) }
        XCTAssertEqual(recents.colors, (2..<10).reversed().map { red(Double($0) / 10) })
        recents.use(red(0.5))
        XCTAssertEqual(recents.colors.first, red(0.5))
        XCTAssertEqual(recents.colors.count, RecentMarkColors.limit)
        XCTAssertEqual(recents.colors.filter { $0 == red(0.5) }.count, 1, "using a recent colour moves it")
    }

    func testAColourDragRecordsOnlyWhereItSettles() async throws {
        let recents = RecentMarkColors()
        recents.note(red(0.1))
        recents.note(red(0.2))
        recents.note(red(0.3))
        XCTAssertTrue(recents.colors.isEmpty)
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(recents.colors, [red(0.3)])
        recents.note(red(0.4))
        recents.use(red(0.9))
        try await Task.sleep(for: .milliseconds(800))
        XCTAssertEqual(recents.colors, [red(0.9), red(0.3)], "a direct pick replaces the unsettled drag")
    }
}
