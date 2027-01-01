import AppKit
import XCTest

@testable import MacEase

final class HostConfigurationTests: XCTestCase {
    func testOnlyAnExplicitNoKeepsTheHostFromActivating() {
        XCTAssertFalse(HostConfiguration.isInteractive("NO"))
        XCTAssertFalse(HostConfiguration.isInteractive(false))
        XCTAssertFalse(HostConfiguration.isInteractive(NSNumber(value: false)))
        let interactive: [Any?] = [nil, "YES", "", "no", "No", "maybe", "0", true, NSNumber(value: 1), 0.5, [String]()]
        for value in interactive {
            XCTAssertTrue(HostConfiguration.isInteractive(value), "\(String(describing: value))")
        }
    }

    @MainActor
    func testThisTestHostIsTheNonInteractiveConfiguration() {
        XCTAssertFalse(HostConfiguration.current.interactive)
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        XCTAssertFalse(NSApp.servicesProvider is FinderService)
    }
}
