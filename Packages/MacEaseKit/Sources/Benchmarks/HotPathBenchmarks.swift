import Foundation
import MenuCatalog

func benchmarkServiceEntries() {
    let titles = MenuTitles(operation: { $0.rawValue }, preset: { $1 }, kind: { $0.rawValue })
    let menu = MenuFile(
        token: String(repeating: "0", count: 64), hostAvailable: true, visibleOperations: OperationID.allCases,
        titles: titles)
    let selection = (0..<Targets.menuItems).map {
        URL(filePath: "/bench/photo-\($0).heic", directoryHint: .notDirectory)
    }
    let start = ContinuousClock.now
    let matches = MenuLayout.applicableEntries(menu.entries, selection: selection)
    let seconds = (ContinuousClock.now - start) / .seconds(1)
    print("services.applicableEntries entries=\(menu.entries.count) matches=\(matches.count) seconds=\(seconds)")
}
