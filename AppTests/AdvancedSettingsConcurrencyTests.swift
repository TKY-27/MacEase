import XCTest

@testable import MacEase

@MainActor
final class AdvancedSettingsConcurrencyTests: XCTestCase {
    func testRestoredConcurrencyRemainsSelectableUntilAutomaticIsChosen() throws {
        let defaults = try makeIsolatedDefaults()
        let original = SettingsStore(defaults: defaults)
        original.settings.concurrencyLimit = 12
        let restored = SettingsStore(defaults: defaults)
        XCTAssertEqual(restored.settings.effectiveConcurrency, 12)
        XCTAssertEqual(
            AdvancedSettingsView.concurrencyOptions(saved: restored.settings.concurrencyLimit, processors: 8),
            [1, 2, 3, 4, 5, 6, 7, 8, 12])
        restored.settings.concurrencyLimit = 0
        XCTAssertEqual(SettingsStore(defaults: defaults).settings.concurrencyLimit, 0)
        XCTAssertEqual(AdvancedSettingsView.concurrencyOptions(saved: 0, processors: 8), Array(1...8))
    }
}
