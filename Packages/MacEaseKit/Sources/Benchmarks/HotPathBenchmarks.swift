import Engine
import Foundation
import MenuCatalog
import Synchronization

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

func benchmarkBatchEligibility() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "MacEaseEligibility-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let count = 1_000
    let inputs = try (0..<count).map { index in
        let suffix = index == count - 1 ? "txt" : "csv"
        let url = folder.appending(path: "table-\(index).\(suffix)", directoryHint: .notDirectory)
        try Data("value\n1\n".utf8).write(to: url)
        return url
    }
    let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
    let settings = Settings()
    let request = OperationRequest(op: .textConvert, options: .text(.convert(.csvToJSON)), inputs: inputs)
    let start = ContinuousClock.now
    let batch = OperationPlanner.batch(for: request, settings: settings)
    let result = await engine.run(batch, settings: settings) { _ in }
    let seconds = (ContinuousClock.now - start) / .seconds(1)
    guard result.outcomes == Array(repeating: .failed(.invalidInput(.unsupportedFileType)), count: count) else {
        throw BenchError(description: "Mixed batch returned unexpected outcomes")
    }
    print("text.convert.batchEligibility rejected=\(count) seconds=\(seconds)")
}

func benchmarkShortRecords() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "MacEaseLines-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let count = 100_000
    let source = folder.appending(path: "lines.txt")
    let original = Data(String(repeating: "alpha  \n", count: count).utf8)
    try original.write(to: source)
    let start = ContinuousClock.now
    let outputs = try await run(.textLines, preset: "trim", on: [source])
    let seconds = (ContinuousClock.now - start) / .seconds(1)
    guard let output = outputs.first,
        try Data(contentsOf: output) == Data(String(repeating: "alpha\n", count: count).utf8),
        try Data(contentsOf: source) == original
    else { throw BenchError(description: "Trim returned unexpected bytes") }
    print("text.lines.shortRecords lines=\(count) seconds=\(seconds)")
}

func benchmarkBatchProgress() async throws {
    let support = FileManager.default.temporaryDirectory.appending(path: "MacEaseProgress-\(UUID().uuidString)")
    let engine = try JobEngine(supportDirectory: support, concurrency: 1)
    defer { try? FileManager.default.removeItem(at: support) }
    let count = 1_000
    let updates = 200
    let work = WorkItem(inputs: []) { context in
        context.phase(.encoding)
        for step in 0..<updates { context.progress(Double(step) / Double(updates * 1_000)) }
        return .skipped(.alreadyDone)
    }
    let batch = Batch(operation: .anyChecksum, items: Array(repeating: work, count: count))
    let last = Mutex<BatchProgress?>(nil)
    let start = ContinuousClock.now
    let result = await engine.run(batch, settings: Settings(), reporting: .activity) { progress in
        last.withLock { $0 = progress }
    }
    let seconds = (ContinuousClock.now - start) / .seconds(1)
    guard result.outcomes == Array(repeating: .skipped(.alreadyDone), count: count),
        let final = last.withLock({ $0 }), final.completedItems == count,
        final.sequence == UInt64(count * (updates + 4))
    else { throw BenchError(description: "Progress stream did not finish every row") }
    print("engine.progress.largeBatch events=\(final.sequence) seconds=\(seconds)")
}
