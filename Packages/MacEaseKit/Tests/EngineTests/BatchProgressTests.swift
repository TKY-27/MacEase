import Foundation
import MenuCatalog
import Synchronization
import Testing

@testable import Engine

@Suite(TestTemporaryFolders()) struct BatchProgressTests {
    @Test func activityDeliversTheSameSnapshotsAsFilteringEveryUpdate() async throws {
        let folder = try TestVolume.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let engine = try JobEngine(supportDirectory: folder, concurrency: 1)
        let work = WorkItem(inputs: []) { context in
            for phase in [ItemPhase.decoding, .searching, .encoding, .encoding, .verifying] {
                context.phase(phase)
                for step in 0...30 { context.progress(Double(step) / 1_000) }
                for fraction in [0.0, 0.999, 1.0, 1.0] { context.progress(fraction) }
            }
            return .skipped(.alreadyDone)
        }
        let batch = Batch(operation: .anyChecksum, items: [work])
        let raw = Mutex<[BatchProgress]>([])
        _ = await engine.run(batch, settings: Settings()) { update in raw.withLock { $0.append(update) } }
        var lastFraction = -1.0
        var lastMilestone = -1
        let expected = raw.withLock { $0 }.filter { update in
            var hasher = Hasher()
            hasher.combine(update.completedItems)
            hasher.combine(update.currentItem)
            if let current = update.currentItem { hasher.combine(update.itemPhases[current].rawValue) }
            let milestone = hasher.finalize()
            let fraction = update.currentFileFraction ?? -1
            guard
                fraction - lastFraction >= 0.01 || fraction < lastFraction || (fraction >= 1 && lastFraction < 1)
                    || milestone != lastMilestone
            else { return false }
            lastFraction = fraction
            lastMilestone = milestone
            return true
        }
        let activity = Mutex<[BatchProgress]>([])
        _ = await engine.run(batch, settings: Settings(), reporting: .activity) { update in
            activity.withLock { $0.append(update) }
        }
        let reported = activity.withLock { $0 }
        #expect(reported.map(\.sequence) == expected.map(\.sequence))
        for (actual, reference) in zip(reported, expected) {
            #expect(actual.fraction == reference.fraction)
            #expect(actual.completedItems == reference.completedItems)
            #expect(actual.currentItem == reference.currentItem)
            #expect(actual.itemPhases == reference.itemPhases)
            #expect(actual.itemOutcomes == reference.itemOutcomes)
            #expect(actual.stageFractions == reference.stageFractions)
            #expect(actual.elapsedSeconds.count == reference.elapsedSeconds.count)
        }
    }

    @Test func concurrentSnapshotsMatchThePhaseScan() async throws {
        let folder = try TestVolume.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let engine = try JobEngine(supportDirectory: folder, concurrency: 4)
        let batch = Batch(
            operation: .anyChecksum,
            items: (0..<16).map { index in
                WorkItem(inputs: []) { context in
                    for phase in [ItemPhase.searching, .queued, .encoding] {
                        context.phase(phase)
                        await Task.yield()
                        context.progress(Double(index) / 16)
                    }
                    return .skipped(.alreadyDone)
                }
            })
        let reports = Mutex<[BatchProgress]>([])
        _ = await engine.run(batch, settings: Settings()) { update in reports.withLock { $0.append(update) } }
        let updates = reports.withLock { $0 }
        for (offset, update) in updates.enumerated() {
            let phases = update.itemPhases
            let completed = phases.count { $0 == .finished }
            let current =
                phases.indices.first { phases[$0] != .queued && phases[$0] != .finished }
                ?? phases.firstIndex { $0 != .finished }
            #expect(update.sequence == UInt64(offset + 1))
            #expect(update.completedItems == completed)
            #expect(update.fraction == Double(completed) / Double(phases.count))
            #expect(update.currentItem == current)
        }
    }

    @Test func progressCountsFinishedItemsAndNamesTheNextOne() async throws {
        let folder = try TestVolume.makeFolder()
        defer { #expect(throws: Never.self) { try FileManager.default.removeItem(at: folder) } }
        let engine = try JobEngine(supportDirectory: folder.appending(path: "support"), concurrency: 1)
        let inputs = [folder.appending(path: "a.txt"), folder.appending(path: "b.txt")]
        let batch = Batch(
            operation: .anyChecksum,
            items: inputs.map { url in WorkItem(inputs: [url]) { _ in .skipped(.alreadyDone) } })
        let updates = Mutex<[BatchProgress]>([])

        _ = await engine.run(batch, settings: Settings()) { progress in
            updates.withLock { $0.append(progress) }
        }

        let reported = updates.withLock { $0 }
        #expect(reported.contains { $0.completedItems == 1 && $0.currentItem != nil })
        let last = try #require(reported.last)
        #expect(last.completedItems == 2)
        #expect(last.fraction == 1)
        #expect(last.currentItem == nil)
    }
}
