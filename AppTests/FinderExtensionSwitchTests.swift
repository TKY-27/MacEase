import FinderSync
import XCTest

@testable import MacEase

final class FinderExtensionSwitchTests: XCTestCase {
    private static let succeeds = URL(fileURLWithPath: "/usr/bin/true")
    private static let fails = URL(fileURLWithPath: "/usr/bin/false")
    private static let missing = URL(fileURLWithPath: "/nonexistent/pluginkit")

    func testReportsOnWhenStateReadsBackOn() async {
        let failure = await failure(tool: Self.succeeds, enabled: true)
        XCTAssertNil(failure)
    }

    func testCleanExitWithoutStateChangeFallsBack() async {
        let failure = await failure(tool: Self.succeeds, enabled: false)
        XCTAssertEqual(failure, .unchanged)
    }

    func testFailedSwitchFallsBackEvenIfStateReadsOn() async {
        let failure = await failure(tool: Self.fails, enabled: true)
        XCTAssertEqual(failure, .refused)
    }

    func testMissingToolFallsBack() async {
        let failure = await failure(tool: Self.missing, enabled: false)
        XCTAssertEqual(failure, .refused)
    }

    private func failure(tool: URL, enabled: Bool) async -> FinderExtensionSwitchError? {
        do {
            try await FIFinderSyncController.turnOnExtension(tool: tool) { enabled }
            return nil
        } catch {
            return error
        }
    }
}
