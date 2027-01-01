import AppKit
import Engine
import Formats
import MenuCatalog
import XCTest

@testable import MacEase

@MainActor
final class ActivityUpdateTests: XCTestCase {
    func testSuccessfulWarningsStaySuccessfulAndBecomeGroupedNotes() async throws {
        let outcome = try await runBatch([
            { context in
                context.warn(.imageMetadataDropped([.exif]))
                context.warn(.imageMetadataDropped([.exif]))
                return .text("first", .report)
            },
            { context in
                context.warn(.imageMetadataDropped([.exif]))
                return .text("second", .report)
            },
        ])
        let result = ActivityResult(outcome)
        XCTAssertEqual(result.status, .done)
        XCTAssertEqual(result.systemImage, "checkmark.circle.fill")
        XCTAssertFalse(result.isFailure)
        XCTAssertTrue(result.problems.isEmpty)
        XCTAssertEqual(result.noteCount, 2)
        XCTAssertEqual(result.warnings.count, 1)
        XCTAssertEqual(result.warnings.first?.count, 2)
        XCTAssertTrue(result.hasCondensedWarnings)
        let summary = BatchSummary(outcome)
        XCTAssertEqual(
            summary.body,
            [String(localized: "\(2) done"), String(localized: "\(2) notes")].formatted(.list(type: .and)))
        XCTAssertFalse(summary.body.contains("EXIF"))
        XCTAssertTrue(summary.details.contains("EXIF"))
        XCTAssertTrue(summary.details.contains("input-1.txt"))
        XCTAssertTrue(summary.details.contains("input-2.txt"))
    }

    func testCleanSuccessNotificationHasOnlyTheSuccessCount() async throws {
        let outcome = try await runBatch([{ _ in .text("result", .report) }])
        XCTAssertEqual(BatchSummary(outcome).body, String(localized: "\(1) done"))
        XCTAssertEqual(ActivityResult(outcome).noteCount, 0)
    }

    func testCancellationAloneDoesNotNotifyOrRequestMenuAttention() async throws {
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = true
        var banners: [String] = []
        let notifier = BatchNotifier(settings: settings) { request, completion in
            banners.append(request.content.body)
            completion(nil)
        }
        let engine = try JobEngine(supportDirectory: makeTemporaryFolder(), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
        let stopped = WorkItem(inputs: []) { _ in throw EngineError.cancelled }
        let failure = WorkItem(inputs: []) { _ in throw EngineError.protectionDiskFull }
        _ = await jobs.run(batch: Batch(operation: .imageConvert, items: [stopped, stopped])).value
        let cancelled = try XCTUnwrap(jobs.completed.first)
        XCTAssertFalse(cancelled.hasFailures)
        XCTAssertEqual(cancelled.summary.title, MenuStrings.operationName(.imageConvert))
        XCTAssertEqual(cancelled.summary.body, String(localized: "Cancelled."))
        XCTAssertTrue(banners.isEmpty)
        _ = await jobs.run(batch: Batch(operation: .imageConvert, items: [stopped, failure])).value
        XCTAssertEqual(jobs.completed.first?.hasFailures, true)
        XCTAssertEqual(banners.count, 1)
        XCTAssertTrue(try XCTUnwrap(banners.first).contains(String(localized: "\(1) failed")))
    }

    func testDecodeFailureExposesTechnicalDetailOutsideTheHeadlineAndNotification() async throws {
        let detail = "Decoder fixture: missing sample at offset 42"
        let outcome = try await runBatch([{ _ in throw EngineError.decodeFailed(detail) }])
        let result = ActivityResult(outcome)
        let problem = try XCTUnwrap(result.problems.first)
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.systemImage, "xmark.octagon.fill")
        XCTAssertTrue(problem.isFailure)
        XCTAssertEqual(problem.technicalDetail, detail)
        let file = "input-1.txt"
        XCTAssertEqual(
            problem.message,
            String(
                localized:
                    "Couldn’t read “\(file)”: decoding failed. Check that the file opens in another app, then retry."))
        XCTAssertFalse(problem.message.contains(detail))
        XCTAssertFalse(BatchSummary(outcome).body.contains(detail))
        XCTAssertTrue(BatchSummary(outcome).details.contains(detail))
        XCTAssertEqual(result.noteCount, 0)
    }

    func testResultReportKeepsMalformedInputCause() async throws {
        let cause = "subtitle line 7 has no timing"
        let outcome = try await runBatch([{ _ in throw EngineError.invalidInput(.malformed(cause)) }])
        let summary = BatchSummary(outcome)
        XCTAssertFalse(summary.body.contains(cause))
        XCTAssertEqual(summary.details.components(separatedBy: cause).count, 2)
    }

    func testResolvedFailuresDisappearFromProblemsAndTheFullReport() async throws {
        let outcome = try await runBatch([
            { _ in throw EngineError.decodeFailed("fixed diagnostic") },
            { _ in throw EngineError.encodeFailed("remaining diagnostic") },
            { _ in throw EngineError.cancelled },
        ])
        let result = ActivityResult(outcome, excluding: [0, 2])
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(result.problems.map(\.technicalDetail), ["remaining diagnostic"])
        XCTAssertTrue(result.details.contains("input-2.txt"))
        XCTAssertTrue(result.details.contains("remaining diagnostic"))
        XCTAssertFalse(result.details.contains("input-1.txt"))
        XCTAssertFalse(result.details.contains("fixed diagnostic"))
        XCTAssertFalse(result.details.contains("input-3.txt"))
        XCTAssertTrue(result.batchSummary.body.contains("1 failed"))
        XCTAssertFalse(result.batchSummary.body.contains("diagnostic"))
    }

    func testMixedResultsKeepFailuresSeparateFromNotesAndSkipsNeutral() async throws {
        let outcome = try await runBatch([
            { context in
                context.warn(.metadataDropped)
                return .text("result", .report)
            },
            { _ in .skipped(.alreadyDone) },
            { _ in throw EngineError.encodeFailed("Encoder fixture") },
        ])
        let result = ActivityResult(outcome)
        XCTAssertEqual(result.status, .problems)
        XCTAssertTrue(result.isFailure)
        XCTAssertEqual(result.systemImage, "xmark.octagon.fill")
        XCTAssertEqual(result.noteCount, 1)
        XCTAssertEqual(result.skipped, 1)
        XCTAssertEqual(result.problems.map(\.isFailure), [false, true])
        XCTAssertEqual(result.problems.last?.technicalDetail, "Encoder fixture")
        XCTAssertFalse(BatchSummary(outcome).body.contains("Encoder fixture"))
        let skipped = ActivityResult(try await runBatch([{ _ in .skipped(.alreadyDone) }]))
        XCTAssertFalse(skipped.isFailure)
        XCTAssertEqual(skipped.systemImage, "info.circle")
    }

    func testTechnicalDetailPreservesDiagnosticsOnlyForSupportedErrors() {
        let detail = "Codec fixture: unsupported profile"
        for error in [
            EngineError.decodeFailed(detail), .encodeFailed(detail), .commitFailed(detail),
            .unexpected(detail), .unsupportedCodec(detail), .invalidInput(.malformed(detail)),
        ] {
            XCTAssertEqual(UserMessages.technicalDetail(error), detail)
            XCTAssertFalse(UserMessages.describeResult(error, file: "clip.mp4").contains(detail))
        }
        XCTAssertNil(UserMessages.technicalDetail(.cancelled))
        XCTAssertNil(UserMessages.technicalDetail(.permissionDenied(.downloads)))
        XCTAssertNil(UserMessages.technicalDetail(.decodeFailed("")))
        XCTAssertEqual(UserMessages.noteCount(1), String(localized: "1 note"))
    }

    func testHistoryRecoveryFailureExplainsHowToResolveConflicts() {
        XCTAssertEqual(
            UserMessages.describeHistoryError(EngineError.renameRecoveryRequired),
            String(localized: "Some names could not be restored. Resolve any name conflicts and try again."))
    }

    func testFallbackErrorsAndPhaseMessages() {
        XCTAssertEqual(UserMessages.describe(ItemPhase.convertingInput), "Converting input")
        XCTAssertEqual(
            UserMessages.describe(
                .insufficientDiskSpace(requiredBytes: 500_000_000, availableBytes: 100_000_000),
                file: "movie.wmv"),
            "Couldn’t process “movie.wmv”: not enough disk space (needs about 500 MB, 100 MB available). Free up space and retry."
        )
        XCTAssertEqual(
            UserMessages.describe(.fallbackToolMissing, file: "movie.wmv"),
            "Couldn’t read “movie.wmv”: the media converter component is missing. Reinstall MacEase and retry.")
        XCTAssertEqual(
            UserMessages.describe(.fallbackConversionUnfaithful("audio channel layout: quad != 5.0"), file: "song.wv"),
            "Couldn’t process “song.wv”: the file couldn’t be converted faithfully. Nothing was changed.")
        XCTAssertEqual(
            UserMessages.technicalDetail(.fallbackConversionUnfaithful("audio channel layout: quad != 5.0")),
            "audio channel layout: quad != 5.0")
        XCTAssertEqual(
            UserMessages.describe(ItemWarning.keptAsNewFileForFormat),
            "Saved as a new file: MacEase cannot write the original format.")
        XCTAssertEqual(
            UserMessages.describe(ItemWarning.videoVariableFrameRateConverted),
            "Variable frame timing converted to a constant frame rate; original kept.")
        XCTAssertNil(UserMessages.technicalDetail(.insufficientDiskSpace(requiredBytes: 1, availableBytes: 0)))
        XCTAssertNil(UserMessages.technicalDetail(.fallbackToolMissing))
    }

    func testReverseCapacityMessageStatesRequiredAndAvailableSpace() {
        let reason = EngineError.insufficientDiskSpace(
            requiredBytes: 20_000_000_000, availableBytes: 1_000_000_000)
        XCTAssertEqual(
            UserMessages.describe(reason, file: "clip.mov"),
            "Couldn’t process “clip.mov”: not enough disk space (needs about 20 GB, 1 GB available). Free up space and retry."
        )
    }

    func testPauseLabelRequiresOnlyInPlaceExtractionWork() {
        var batch = JobCenter.ActiveBatch(
            id: UUID(), batchID: UUID(), operation: .archiveHatchExtract, fileNames: ["bundle.zip"])
        XCTAssertFalse(batch.canPauseArchiveExtraction)
        batch.itemPhases = [.extractingInPlace]
        XCTAssertTrue(batch.canPauseArchiveExtraction)
        batch.itemPhases = [.extractingInPlace, .decoding]
        XCTAssertFalse(batch.canPauseArchiveExtraction)
        batch.itemPhases = [.extractingInPlace, .finished]
        XCTAssertTrue(batch.canPauseArchiveExtraction)
        XCTAssertEqual(UserMessages.describe(.extractingInPlace), "Extracting")
    }

    func testConcurrentJobRefreshExcludesEveryNewHatchSessionUntilPaused() async throws {
        let directory = try makeTemporaryFolder()
        let executable = directory.appending(path: "extract")
        let script = """
            #!/bin/bash
            set -eu
            IFS= read -r request
            folder=$(printf %s "$request" | /usr/bin/plutil -extract directory raw -o - -)
            /bin/mkdir "$folder"
            echo '{"input":"/archive.zip","output":"/output","state":"extracting"}' > "$folder/draft"
            /bin/mv "$folder/draft" "$folder/manifest.json"
            echo '{"event":"progress","fraction":0.5}'
            read -t 20 pause
            test "$pause" = pause
            echo '{"event":"paused","output":"/output"}'
            """
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let archives = try ["A", "B"].map { name in
            let folder = directory.appending(path: name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let archive = folder.appending(path: "archive.zip")
            let writer = Process()
            writer.executableURL = URL(filePath: "/usr/bin/zip")
            writer.arguments = ["-q", "-j", archive.path, executable.path]
            try writer.run()
            writer.waitUntilExit()
            XCTAssertEqual(writer.terminationStatus, 0)
            return archive
        }
        let store = HatchExtractionStore(supportDirectory: directory, executableURL: executable)
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = false
        let engine = try JobEngine(supportDirectory: directory, concurrency: 2, hatchExtractions: store)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        let extraction = jobs.run(
            OperationRequest(
                op: .archiveHatchExtract, options: .archive(.hatchExtract(password: nil)), inputs: archives))
        defer { extraction.cancel() }
        let deadline = ContinuousClock.now + .seconds(10)
        while try store.sessions().count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        let running = try XCTUnwrap(jobs.active.first)
        XCTAssertEqual(running.operation, .archiveHatchExtract)
        let other = WorkItem(inputs: [], lane: .download) { _ in .skipped(.alreadyDone) }
        _ = await jobs.run(batch: Batch(operation: .folderAnalyze, items: [other])).value
        await jobs.refreshRecent()
        let ids = Set(jobs.hatchSessions.map(\.id))
        XCTAssertEqual(ids.count, 2)
        XCTAssertEqual(running.extractionSessionIDs, ids)
        XCTAssertTrue(jobs.pausedExtractions.isEmpty)
        jobs.cancel(running.id)
        let paused = await extraction.value
        XCTAssertEqual(Set(paused?.details.compactMap(\.pausedArchiveSessionID) ?? []), ids)
        XCTAssertEqual(Set(jobs.pausedExtractions.map(\.id)), ids)
    }

    func testResumingOneArchiveLeavesTheOtherSameNamedSessionPaused() async throws {
        let directory = try makeTemporaryFolder()
        let store = HatchExtractionStore(supportDirectory: directory, executableURL: nil)
        for name in ["A", "B"] {
            let folder = store.directory.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let source = directory.appending(path: "\(name)/archive.zip")
            let manifest = ["input": source.path, "output": folder.path, "state": "paused"]
            try JSONEncoder().encode(manifest).write(to: folder.appending(path: "manifest.json"))
        }
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = false
        let engine = try JobEngine(supportDirectory: directory, concurrency: 1, hatchExtractions: store)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        await jobs.refreshRecent()
        let sessions = jobs.pausedExtractions.sorted { $0.input.path < $1.input.path }
        XCTAssertEqual(sessions.map(\.input.lastPathComponent), ["archive.zip", "archive.zip"])
        let first = try XCTUnwrap(sessions.first)
        let second = try XCTUnwrap(sessions.last)
        let finished = expectation(description: "Resume finished")
        jobs.onStart = { [weak jobs] batch in
            XCTAssertEqual(batch.extractionSessionIDs, [first.id])
            XCTAssertEqual(jobs?.pausedExtractions.map(\.id), [second.id])
        }
        jobs.showsFinished = { _, _ in
            finished.fulfill()
            return false
        }
        jobs.resume(first)
        await fulfillment(of: [finished], timeout: 5)
        XCTAssertEqual(Set(jobs.pausedExtractions.map(\.id)), [first.id, second.id])
    }

    func testPowerPointExportFailureExplainsHowToKeepHiddenSlidesPrivate() {
        let error = EngineError.presentationExport(.hiddenSlides)
        let message = UserMessages.describeResult(error, file: "draft.pptx")
        XCTAssertTrue(message.contains("draft.pptx"))
        XCTAssertTrue(message.contains("hidden slides"))
        XCTAssertTrue(message.contains("copy"))
        XCTAssertNil(UserMessages.technicalDetail(error))
        XCTAssertEqual(IssueFailureContext(error: error, operation: .documentConvert).category, .unsupportedFormat)
        XCTAssertEqual(
            IssueFailureContext(error: .presentationExport(.unavailable), operation: .documentConvert).category,
            .toolUnavailable)
    }

    func testHiddenOfficeContentExplainsHowToProtectTheOriginal() {
        for (reason, file, detail) in [
            (PresentationExportFailure.hiddenCells, "budget.xlsx", "hidden sheets"),
            (.hiddenContent, "draft.docx", "tracked deletions"),
        ] {
            let error = EngineError.presentationExport(reason)
            let message = UserMessages.describeResult(error, file: file)
            XCTAssertTrue(message.contains(file))
            XCTAssertTrue(message.contains(detail))
            if reason == .hiddenCells { XCTAssertTrue(message.contains("number format")) }
            XCTAssertTrue(message.contains("copy"))
            XCTAssertNil(UserMessages.technicalDetail(error))
            XCTAssertEqual(IssueFailureContext(error: error, operation: .documentConvert).category, .unsupportedFormat)
        }
    }

    func testUnsupportedArchiveMessagesDescribeExtraction() {
        XCTAssertEqual(
            UserMessages.describeResult(.invalidInput(.unsupportedArchive), file: "image.png"),
            "This file isn’t a supported archive or compressed file.")
        XCTAssertEqual(
            UserMessages.describeResult(.invalidInput(.wrappedZIPArchive), file: "bundle.zip.gz"),
            "ZIP archives wrapped in another compression format can’t be extracted. Decompress the outer layer first.")
        let feature = UserMessages.describeResult(
            .invalidInput(.archiveLegacyFeatureUnsupported(.zipCompression(9))), file: "bundle.zip")
        XCTAssertTrue(feature.contains("bundle.zip"))
        XCTAssertTrue(feature.contains("Deflate64"))
        XCTAssertTrue(feature.contains("UTF-8"))
        XCTAssertTrue(feature.contains("The original was not changed."))
    }

    func testArchiveFilenameEncodingMessageExplainsTheRefusal() {
        let message = UserMessages.describeResult(.invalidInput(.archiveNameEncodingUnsupported), file: "legacy.tar")
        XCTAssertTrue(message.contains("legacy.tar"))
        XCTAssertTrue(message.contains("language preferences"))
        XCTAssertTrue(message.contains("UTF-8"))
        XCTAssertTrue(message.contains("choose the encoding"))
        XCTAssertEqual(
            ArchiveBrowserError.zip(.unsupportedNameEncoding).localizedDescription,
            "This archive uses a text encoding for file names that MacEase can’t read.")
    }

    func testArchiveLimitsAndCollisionsNameTheFileAndNextStep() {
        let limits: [(ArchiveInspectionLimit, String)] = [
            (.duration, "10-second"), (.entries, "100,000"), (.metadata, "32 MiB"), (.depth, "256"),
            (.volumes, "10,000"), (.linkTarget, "64 KiB"), (.compressionLayers, "single outer"),
            (.expansion(limitBytes: 1 << 30), "expanded-size"),
        ]
        for (limit, expected) in limits {
            let message = UserMessages.describeResult(
                .invalidInput(.archiveNameInspectionLimit(limit)), file: "bundle.zip")
            XCTAssertTrue(message.contains("bundle.zip"))
            XCTAssertTrue(message.contains(expected))
            XCTAssertTrue(message.contains("another archive app"))
        }
        let collision = UserMessages.describeResult(
            .invalidInput(.archiveNameCollision(first: "1: Readme.txt", second: "2: readme.txt")), file: "bundle.zip")
        XCTAssertTrue(collision.contains("bundle.zip"))
        XCTAssertTrue(collision.contains("1: Readme.txt"))
        XCTAssertTrue(collision.contains("2: readme.txt"))
        XCTAssertTrue(collision.contains("distinct file and folder names"))
    }

    func testMalformedToolDiagnosticStaysOutOfNotifications() async throws {
        let detail = "yt_dlp.utils.DownloadError\n  File downloader.py, line 42"
        let outcome = try await runBatch([{ _ in throw EngineError.invalidInput(.malformed(detail)) }])
        let problem = try XCTUnwrap(ActivityResult(outcome).problems.first)
        XCTAssertEqual(problem.technicalDetail, detail)
        XCTAssertFalse(problem.message.contains("yt_dlp.utils"))
        XCTAssertFalse(problem.message.contains("\n"))
        XCTAssertFalse(BatchSummary(outcome).body.contains("yt_dlp.utils"))
        XCTAssertFalse(BatchSummary(outcome).body.contains("downloader.py"))
        XCTAssertTrue(UserMessages.describe(.invalidInput(.malformed(detail)), file: "input.mp4").contains(detail))
    }

    private func runBatch(_ actions: [@Sendable (ItemContext) throws -> ItemResult]) async throws -> BatchOutcome {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let engine = try JobEngine(supportDirectory: directory, concurrency: 1)
        defer {
            do { try FileManager.default.removeItem(at: directory) } catch {
                XCTFail("Fixture cleanup failed: \(error)")
            }
        }
        let work = try actions.enumerated().map { index, action in
            let input = directory.appendingPathComponent("input-\(index + 1).txt")
            try Data("fixture".utf8).write(to: input)
            return WorkItem(inputs: [input]) { context in try action(context) }
        }
        return await engine.run(Batch(operation: .imageConvert, items: work), settings: Settings()) { _ in }
    }

    func testPermissionFailureKeepsSettingsActionWithoutDuplicateBanner() async throws {
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        var banners: [String] = []
        let notifier = BatchNotifier(settings: settings) { request, completion in
            banners.append(request.content.categoryIdentifier)
            completion(nil)
        }
        let engine = try JobEngine(supportDirectory: makeTemporaryFolder(), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
        let activity = ActivityWindow(jobs: jobs, notifier: notifier)
        let work = WorkItem(inputs: []) { _ in throw EngineError.permissionDenied(.downloads) }
        let finished = await jobs.run(batch: Batch(operation: .folderAnalyze, items: [work])).value
        let outcome = try XCTUnwrap(finished)
        XCTAssertEqual(ActivityResult(outcome).problems.first?.permissionLocation, .downloads)
        XCTAssertTrue(NSApp.windows.contains { $0.delegate === activity && $0.isVisible })
        XCTAssertTrue(banners.isEmpty)
        activity.dismissBatch(outcome.batchID)
        notifier.notify(outcome)
        XCTAssertEqual(banners, ["permission"])
    }

    func testLongJobShowsProgressOnlyOnRequestAndDisappearsBeforeUndo() async throws {
        let directory = try makeTemporaryFolder()
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        var banners: [String] = []
        let notifier = BatchNotifier(settings: settings) { request, completion in
            banners.append(request.identifier)
            completion(nil)
        }
        let engine = try JobEngine(supportDirectory: directory.appending(path: "engine"), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
        let activity = ActivityWindow(jobs: jobs, notifier: notifier)
        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let output = directory.appending(path: "report.txt")
        let work = WorkItem(inputs: []) { context in
            for await _ in gate.stream { break }
            let staged = try context.stagingURL(for: directory, name: "report.txt")
            try Data("report".utf8).write(to: staged)
            context.warn(.metadataDropped)
            return .derived(
                nextTo: output, outputs: [StagedFile(url: staged, name: "report.txt", check: .text(.utf8))])
        }
        let batch = Batch(operation: .folderAnalyze, items: [work])
        let started = expectation(description: "Activity registered the running batch")
        let register = jobs.onStart
        jobs.onStart = { running in
            register?(running)
            started.fulfill()
        }
        let task = jobs.run(batch: batch)
        await fulfillment(of: [started], timeout: 5)
        try await Task.sleep(for: .milliseconds(2_150))
        XCTAssertEqual(jobs.active.map(\.batchID), [batch.id])
        XCTAssertFalse(NSApp.windows.contains { $0.delegate === activity && $0.isVisible })
        activity.show(activating: false)
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        XCTAssertTrue(panel.isVisible)
        gate.continuation.finish()
        let finished = await task.value
        let outcome = try XCTUnwrap(finished)
        XCTAssertEqual(ActivityResult(outcome).noteCount, 1)
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(banners, [batch.id.uuidString])
        XCTAssertEqual(jobs.completed.count, 1)
        XCTAssertTrue(jobs.sessions.isEmpty)
        activity.show(activating: false)
        XCTAssertFalse(panel.isVisible)
        await jobs.refreshRecent()
        XCTAssertEqual(jobs.recent.first?.id, batch.id)
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "report")
        let undo = try await jobs.undoBatch(batch.id)
        XCTAssertEqual(undo, [.restored])
        XCTAssertFalse(FileManager.default.fileExists(atPath: output.path))
    }

    func testClosingActivityClearsFailedResultButKeepsHistoryUndo() async throws {
        let suite = "MacEaseActivityTests-\(UUID().uuidString)"
        let defaults = try makeIsolatedDefaults()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer {
            try? FileManager.default.removeItem(at: directory)
        }
        let settings = SettingsStore(defaults: defaults)
        settings.notificationsEnabled = false
        let engine = try JobEngine(supportDirectory: directory, concurrency: 1)
        let notifier = BatchNotifier(settings: settings)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: notifier)
        let activity = ActivityWindow(jobs: jobs, notifier: notifier)
        let output = directory.appendingPathComponent("result.txt")
        let successful = await engine.saveReport("report", to: output, operation: .folderAnalyze)
        let successID = UUID()
        let success = JobCenter.ActiveBatch(
            id: successID, batchID: successful.batchID, operation: .folderAnalyze, fileNames: ["result.txt"])
        activity.started(success)
        XCTAssertFalse(activity.finished(success, outcome: successful))
        activity.show(activating: false)
        XCTAssertFalse(NSApp.windows.contains { $0.delegate === activity && $0.isVisible })

        let invalid = try XCTUnwrap(URL(string: "https://example.invalid/result.txt"))
        let failed = await engine.saveReport("report", to: invalid, operation: .folderAnalyze)
        let failureID = UUID()
        let failure = JobCenter.ActiveBatch(
            id: failureID, batchID: failed.batchID, operation: .folderAnalyze, fileNames: ["result.txt"])
        activity.started(failure)
        XCTAssertTrue(activity.finished(failure, outcome: failed))
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        XCTAssertTrue(panel.isVisible)
        activity.dismissBatch(successful.batchID)
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(activity.windowShouldClose(panel) == false)
        XCTAssertFalse(panel.isVisible)
        activity.show(activating: false)
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        let records = await engine.history.records
        let record = try XCTUnwrap(records.first { $0.id == successful.batchID })
        XCTAssertTrue(record.canUndo)
        XCTAssertTrue(jobs.canUndo(successful.batchID))
    }

    func testAvailableUpdateNotifiesDailyAcrossLaunchAndNewVersionImmediately() throws {
        let defaults = try makeIsolatedDefaults()
        let settings = SettingsStore(defaults: defaults)
        let running = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let major = try XCTUnwrap(SemanticVersion(running)).components[0]
        let first = "\(major + 1).0.0"
        let second = "\(major + 2).0.0"
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        var notices: [String] = []
        let checker = UpdateChecker(settings: settings, defaults: defaults)
        checker.onAvailableRelease = { release in
            notices.append(release.version)
            return true
        }
        checker.applyLatestRelease(first, checkedAt: day)
        checker.applyLatestRelease(first, checkedAt: day.addingTimeInterval(23 * 60 * 60))
        XCTAssertEqual(notices, [first])
        XCTAssertEqual(checker.availableRelease?.version, first)

        let relaunched = UpdateChecker(settings: settings, defaults: defaults)
        relaunched.onAvailableRelease = { release in
            notices.append(release.version)
            return true
        }
        relaunched.applyLatestRelease(first, checkedAt: day.addingTimeInterval(24 * 60 * 60))
        relaunched.applyLatestRelease(second, checkedAt: day.addingTimeInterval(24 * 60 * 60 + 1))
        XCTAssertEqual(notices, [first, first, second])
        relaunched.applyLatestRelease(running, checkedAt: day.addingTimeInterval(2 * 24 * 60 * 60))
        XCTAssertNil(relaunched.availableRelease)
    }

    func testDisabledUpdateNoticeDoesNotConsumeDailyReminder() throws {
        let defaults = try makeIsolatedDefaults()
        let settings = SettingsStore(defaults: defaults)
        let running = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)
        let major = try XCTUnwrap(SemanticVersion(running)).components[0]
        let checker = UpdateChecker(settings: settings, defaults: defaults)
        var permitted = false
        var notices = 0
        checker.onAvailableRelease = { _ in
            notices += 1
            return permitted
        }
        let version = "\(major + 1).0.0"
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        checker.applyLatestRelease(version, checkedAt: day)
        permitted = true
        checker.applyLatestRelease(version, checkedAt: day.addingTimeInterval(60))
        XCTAssertEqual(notices, 2)
        checker.applyLatestRelease(version, checkedAt: day.addingTimeInterval(120))
        XCTAssertEqual(notices, 2)
    }
}
