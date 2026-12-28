import AVFoundation
import AppKit
import CoreMedia
import MenuCatalog
import SwiftUI
import Synchronization
import UserNotifications
import XCTest

@testable import Engine
@testable import MacEase

@MainActor
final class StreamConsentTests: XCTestCase {
    func testActivityAsksOnlyAboutAffectedFilesAndResubmitsExactlyThoseKinds() async throws {
        let directory = try workspace()
        let timecoded = try await timecodedClip(in: directory)
        let plain = directory.appending(path: "plain.mp4")
        try FileManager.default.copyItem(at: try fixture(), to: plain)
        let original = try Data(contentsOf: timecoded)
        let (jobs, activity, store) = try makeActivity(in: directory)

        let first = try await runSpeed([timecoded, plain], jobs: jobs, settings: store.planning)
        guard case .failed(.invalidInput(.unpreservedStreams([.timecode]))) = first.outcomes[0],
            case .succeeded = first.outcomes[1]
        else { return XCTFail("unexpected outcomes \(first.outcomes)") }

        let session = try XCTUnwrap(jobs.sessions[first.batchID])
        let result = ActivityResult(first, awaitingConsent: session)
        XCTAssertTrue(result.problems.isEmpty, "a question is not a failure")
        XCTAssertFalse(result.isFailure)
        XCTAssertEqual(result.confirmations.map(\.file), ["timecoded.mov"])
        XCTAssertEqual(result.summary, "Done. 1 file needs your confirmation.")
        let completed = try XCTUnwrap(jobs.completed.first)
        XCTAssertFalse(completed.hasFailures)
        XCTAssertEqual(
            completed.summary.body, "1 done\n“timecoded.mov” contains timecode, which MacEase can’t carry over.")
        XCTAssertTrue(jobs.canContinueWithoutStreams(first.batchID))
        XCTAssertFalse(jobs.canRetry(first.batchID), "a plain retry would only fail again")
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(activity.windowShouldClose(panel))
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(jobs.canContinueWithoutStreams(first.batchID))
        activity.show(activating: false)
        XCTAssertTrue(panel.isVisible)
        XCTAssertEqual(try Data(contentsOf: timecoded), original)
        XCTAssertEqual(try files(in: directory), ["engine", "plain.mp4", "plain_speed2x.mp4", "timecoded.mov"])

        let retried = try await continueAndWait(first.batchID, jobs: jobs)
        XCTAssertEqual(retried.request.inputs, [timecoded])
        XCTAssertEqual(retried.request.omittedStreams, [.timecode])
        guard case .succeeded(let outputs, let warnings) = retried.outcome.outcomes.first else {
            return XCTFail("consented retry failed: \(retried.outcome.outcomes)")
        }
        XCTAssertEqual(warnings, [.streamsOmitted([.timecode])])
        XCTAssertEqual(outputs.count, 1)
        XCTAssertEqual(try Data(contentsOf: timecoded), original)
        XCTAssertTrue(jobs.sessions.isEmpty)
        XCTAssertTrue(jobs.active.isEmpty)
        XCTAssertFalse(jobs.canContinueWithoutStreams(first.batchID), "one consent runs once")
        XCTAssertFalse(panel.isVisible)
        activity.show(activating: false)
        XCTAssertFalse(panel.isVisible)
    }

    func testDismissingTheQuestionWritesNothing() async throws {
        let directory = try workspace()
        let timecoded = try await timecodedClip(in: directory)
        let original = try Data(contentsOf: timecoded)
        let (jobs, activity, store) = try makeActivity(in: directory)
        let first = try await runSpeed([timecoded], jobs: jobs, settings: store.planning)
        XCTAssertTrue(jobs.canContinueWithoutStreams(first.batchID))
        let known = Set(jobs.sessions.keys)

        activity.dismissBatch(first.batchID)
        XCTAssertFalse(jobs.canContinueWithoutStreams(first.batchID))
        jobs.continueWithoutStreams(first.batchID)
        XCTAssertTrue(jobs.active.isEmpty)
        XCTAssertEqual(Set(jobs.sessions.keys), known.subtracting([first.batchID]))
        XCTAssertEqual(try Data(contentsOf: timecoded), original)
        XCTAssertEqual(try files(in: directory), ["engine", "timecoded.mov"])
    }

    func testEveryAffectedFileIsShownAndOnlyThoseAreResubmitted() async throws {
        let directory = try workspace()
        let source = try await timecodedClip(in: directory)
        let clips = try (1...6).map { index in
            let clip = directory.appending(path: "clip-\(index).mov")
            try FileManager.default.copyItem(at: source, to: clip)
            return clip
        }
        try FileManager.default.removeItem(at: source)
        let (jobs, activity, store) = try makeActivity(in: directory)
        let first = try await runSpeed(clips, jobs: jobs, settings: store.planning)
        let session = try XCTUnwrap(jobs.sessions[first.batchID])
        let result = ActivityResult(first, awaitingConsent: session)
        XCTAssertEqual(result.status, .awaitingConfirmation)
        XCTAssertEqual(result.statusText, "6 files need your confirmation.")
        let completed = try XCTUnwrap(jobs.completed.first)
        XCTAssertFalse(completed.hasFailures)
        XCTAssertEqual(completed.summary.title, MenuStrings.operationName(.videoSpeed))
        XCTAssertFalse(completed.summary.details.contains("failed"))
        XCTAssertEqual(result.confirmations.map(\.file), clips.map(\.lastPathComponent))
        XCTAssertTrue(result.confirmations.allSatisfy { $0.streams == [.timecode] })

        let retried = try await continueAndWait(first.batchID, jobs: jobs)
        XCTAssertEqual(retried.request.inputs, clips)
        XCTAssertEqual(retried.outcome.outcomes.count, 6)
        XCTAssertTrue(retried.outcome.outcomes.allSatisfy { if case .succeeded = $0 { true } else { false } })
        activity.dismissBatch(first.batchID)
    }

    func testLastDownloadDecisionClearsOnlyItsOwnGroupAndHidesActivity() async throws {
        let directory = try workspace()
        let receipt = #"{"id":"fixture","title":"Fixture","webpage_url":"https://example.com/video"}"#
        let probe = #"{"streams":[{"codec_type":"video","nb_read_packets":"1"},{"codec_type":"subtitle"}]}"#
        for (name, script) in [
            "python3": "echo '\(receipt)' > selected.json\necho video > download.mp4",
            "qjs": "exit 0", "ffprobe": "echo '\(probe)'",
            "ffmpeg": "case \"$*\" in *download.mp4*) echo converted > converted.mp4;; esac",
        ] {
            let executable = directory.appending(path: name)
            try Data("#!/bin/sh\n\(script)\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
        let tools = try MediaDownloadTools(directory: directory)
        let page = try XCTUnwrap(URL(string: "https://example.com/video"))
        let source = MediaSource(
            id: page.absoluteString + "#fixture", webpageURL: page, title: "Fixture", duration: nil, resolutions: [],
            subtitles: [], isPlaylistEntry: false)
        let request = MediaDownloadRequest(
            destination: directory, selections: Array(repeating: .init(source: source, format: .mp4), count: 2))
        let (jobs, activity, _) = try makeActivity(in: directory)
        for approvesLast in [false, true] {
            let (id, task) = try jobs.runDownload(request, tools: tools)
            _ = await task.value
            let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
            XCTAssertTrue(panel.isVisible)
            XCTAssertEqual(jobs.downloadSessions[id]?.pending, [0, 1])
            jobs.resolveDownloads(id, indices: [0], approve: false)
            XCTAssertEqual(jobs.downloadSessions[id]?.pending, [1])
            XCTAssertTrue(panel.isVisible)
            jobs.resolveDownloads(id, indices: [1], approve: approvesLast)
            if approvesLast {
                try await eventually { jobs.completed.count == 3 }
                XCTAssertEqual(jobs.completed.first?.hasFailures, false)
            }
            XCTAssertTrue(jobs.downloadSessions.isEmpty)
            XCTAssertFalse(panel.isVisible)
            activity.show(activating: false)
            XCTAssertFalse(panel.isVisible)
            XCTAssertEqual(
                FileManager.default.fileExists(atPath: directory.appending(path: "Fixture.mp4").path), approvesLast)
        }
    }

    func testRetryAfterStagingRecoversClearsBothRows() async throws {
        let directory = try workspace()
        let clip = directory.appending(path: "plain.mov")
        try FileManager.default.copyItem(at: try fixture(), to: clip)
        let (jobs, activity, store) = try makeActivity(in: directory)
        store.settings.outputMode = .newFile
        let registry = directory.appending(path: "engine/staging.json")
        try Data("invalid".utf8).write(to: registry)
        let first = await jobs.run(
            OperationRequest(op: .videoConvert, options: .video(.convert(.mp4)), inputs: [clip])
        ).value
        let failure = try XCTUnwrap(first)
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        XCTAssertTrue(panel.isVisible)
        XCTAssertTrue(jobs.canRetry(failure.batchID))
        try FileManager.default.removeItem(at: registry)
        jobs.retry(failure.batchID)
        try await eventually { jobs.completed.count == 2 }
        XCTAssertEqual(jobs.completed.map(\.hasFailures), [false, true])
        XCTAssertTrue(jobs.sessions.isEmpty)
        XCTAssertFalse(panel.isVisible)
        activity.show(activating: false)
        XCTAssertFalse(panel.isVisible)
        let records = await jobs.engine.history.records
        XCTAssertEqual(records.count, 1)
        XCTAssertTrue(records.first?.canUndo == true)
    }

    func testFinishingATrimRetryDoesNotUnlockAnotherFileInTheSameBatch() async throws {
        let directory = try workspace()
        let (jobs, activity, _) = try makeActivity(in: directory)
        let clip = directory.appending(path: "long.mp4")
        try FileManager.default.copyItem(at: fixture(), to: clip)
        let broken = try brokenMovie(in: directory)
        var preset = try XCTUnwrap(PresetLibrary.bundledPresets.first { $0.id == "line" })
        preset.video?.maxDurationSeconds = 0.01
        let options = OperationOptions.video(.compress(VideoCompression(goal: .platform(preset))))
        var trim: JobCenter.RetryOrigin?
        jobs.askAgain = { [weak jobs] _, files, reason in
            guard files == [clip], case .tooLong = reason else { return false }
            trim = jobs?.promptOrigin
            return true
        }
        let result = await jobs.run(OperationRequest(op: .videoCompress, options: options, inputs: [clip, broken]))
            .value
        let parent = try XCTUnwrap(result?.batchID)
        defer { activity.dismissBatch(parent) }
        let origin = try XCTUnwrap(trim)
        XCTAssertEqual(origin.itemIndices, [0])
        XCTAssertEqual(jobs.retryableIndices(parent), [1])

        let gate = AsyncStream<Void>.makeStream()
        defer { gate.continuation.finish() }
        let held = expectation(description: "Video lane occupied")
        let barrier = WorkItem(inputs: [], lane: .hardwareVideo) { _ in
            held.fulfill()
            for await _ in gate.stream { break }
            return .skipped(.alreadyDone)
        }
        let blocker = jobs.run(batch: Batch(operation: .videoEdit, items: [barrier]))
        await fulfillment(of: [held], timeout: 5)
        let trimmed = jobs.run(
            OperationRequest(op: .videoCompress, options: options, inputs: [clip]), retryOrigin: origin)
        jobs.retry(parent)
        try await eventually { jobs.active.count == 3 }
        let retry = try XCTUnwrap(jobs.active.first { $0.fileNames == [broken.lastPathComponent] })
        XCTAssertFalse(jobs.canRetry(parent))
        trimmed.cancel()
        let stopped = await trimmed.value
        XCTAssertEqual(stopped?.outcomes, [.failed(.cancelled)])
        XCTAssertTrue(jobs.active.contains { $0.id == retry.id })
        XCTAssertFalse(jobs.canRetry(parent))
        jobs.cancel(retry.id)
        try await eventually { jobs.canRetry(parent) }
        gate.continuation.finish()
        _ = await blocker.value
    }

    func testSavingAgainInTheSamePhotoVideoOrLINEEditorClearsItsFailure() async throws {
        for op in [OperationID.imageEdit, .videoEdit, .videoCompress] {
            let directory = try workspace()
            let (jobs, activity, store) = try makeActivity(in: directory)
            store.settings.outputMode = .newFile
            let panels = makePanels(jobs: jobs, store: store, in: directory)
            let source = directory.appending(path: op == .imageEdit ? "image.png" : "clip.mp4")
            if op == .imageEdit {
                let image = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 80, height: 60))
                let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
                try CIContext().writePNGRepresentation(of: image, to: source, format: .RGBA8, colorSpace: space)
            } else {
                try FileManager.default.copyItem(at: try fixture(), to: source)
            }
            if op == .videoCompress {
                let options = try XCTUnwrap(OperationPlanner.options(for: op, preset: "line", settings: store.planning))
                let request = OperationRequest(op: op, options: options, inputs: [source])
                XCTAssertTrue(panels.askAgain(request, files: [source], reason: .tooLong(limitSeconds: 2)))
            } else {
                panels.present(MenuEntry(op: op, preset: nil, path: ["Edit"]), inputs: [source])
            }
            let view = try XCTUnwrap(visiblePanel(MediaEditorView.self))
            let model = view.model
            try await eventually { model.ready || model.failure != nil }
            XCTAssertNil(model.failure)
            model.change { $0.photo.geometry.quarterTurns = 1 }
            try await eventually { model.canSave }
            let registry = directory.appending(path: "engine/staging.json")
            try Data("invalid".utf8).write(to: registry)
            let failed = await model.saveEdits(replacingOriginal: false, run: view.save)
            XCTAssertFalse(failed)
            XCTAssertNotNil(model.saveFailure)
            let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
            XCTAssertTrue(panel.isVisible)
            if op == .videoEdit {
                await model.saveFrame(run: view.runFrame)
                guard case .failed = model.frameNote else { return XCTFail("Expected frame save failure") }
            }
            try FileManager.default.removeItem(at: registry)
            if op == .videoEdit {
                await model.saveFrame(run: view.runFrame)
                guard case .saved = model.frameNote else { return XCTFail("Frame retry failed") }
                XCTAssertTrue(panel.isVisible, "Saving a frame must leave the failed video export visible")
            }
            let saved = await model.saveEdits(replacingOriginal: false, run: view.save)
            XCTAssertTrue(saved, "\(op) \(model.saveFailure ?? "")")
            XCTAssertFalse(panel.isVisible)
            if op == .videoCompress {
                try await eventually { jobs.completed.first?.operation == .videoCompress }
                XCTAssertEqual(jobs.completed.first?.hasFailures, false)
            }
            activity.show(activating: false)
            XCTAssertFalse(panel.isVisible)
            await panels.closeFeatureWindows()
        }
    }

    func testPanelRetryClearsTheFailureInEitherCompletionOrder() async throws {
        try await exerciseDownloadRetry(retryFirst: true, fromActivity: false)
        try await exerciseDownloadRetry(retryFirst: false, fromActivity: false)
    }

    func testActivityRetryUpdatesTheOpenDownloadAndItsVerifiedReceipt() async throws {
        try await exerciseDownloadRetry(retryFirst: false, fromActivity: true)
    }

    func testCancellingAnActivityRetryEndsTheFailureInBothWindows() async throws {
        try await exerciseDownloadRetry(retryFirst: false, fromActivity: true, cancelRetry: true)
    }

    private func exerciseDownloadRetry(retryFirst: Bool, fromActivity: Bool, cancelRetry: Bool = false) async throws {
        let directory = try workspace()
        let release = directory.appending(path: "release")
        let retry = directory.appending(path: "retry")
        let transfer = """
            for page; do :; done
            case " $* " in
              *" --skip-download "*)
                printf '{"id":"fixture","title":"%s","webpage_url":"%s"}' "${page##*/}" "$page"
                exit 0 ;;
            esac
            case "$page" in
              */first)
                test -f '\(retry.path)' || exit 1
                attempts=0
                while test -f '\(directory.path)/wait'; do
                  attempts=$((attempts + 1))
                  test "$attempts" -lt 600 || exit 2
                  /bin/sleep 0.05
                done ;;
              */second)
                attempts=0
                while ! test -f '\(release.path)'; do
                  attempts=$((attempts + 1))
                  test "$attempts" -lt 600 || exit 2
                  /bin/sleep 0.05
                done ;;
            esac
            printf '{"id":"fixture","title":"%s","webpage_url":"%s"}' "${page##*/}" "$page" > selected.json
            echo video > download.mp4
            """
        let probe =
            #"{"streams":[{"codec_type":"video","codec_name":"h264","width":640,"height":360,"nb_read_packets":"1"}]}"#
        for (name, script) in [
            "python3": transfer, "qjs": "exit 0", "ffprobe": "echo '\(probe)'", "ffmpeg": "exit 0",
        ] {
            let executable = directory.appending(path: name)
            try Data("#!/bin/sh\n\(script)\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
        let tools = try MediaDownloadTools(directory: directory)
        let selections = try ["first", "second"].map { name in
            let page = try XCTUnwrap(URL(string: "https://example.com/" + name))
            return MediaDownloadSelection(
                source: MediaSource(
                    id: page.absoluteString + "#fixture", webpageURL: page, title: name, duration: nil,
                    resolutions: [], subtitles: [], isPlaylistEntry: false))
        }
        var banners: [String] = []
        let (jobs, activity, store) = try makeActivity(in: directory) { request, completion in
            banners.append(request.content.body)
            completion(nil)
        }
        let panels = makePanels(jobs: jobs, store: store, in: directory)
        panels.showMediaDownload(directory, tools: tools)
        let view = try XCTUnwrap(visiblePanel(MediaDownloadView.self))
        let model = view.model
        model.urls = selections.map { $0.source.webpageURL.absoluteString }.joined(separator: " ")
        model.analyze()
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.sources.map(\.title), ["first", "second"])
        model.selectedIDs = Set(model.sources.map(\.id))
        var transferTask: Task<BatchOutcome?, Never>?
        model.download { request in
            let started = try view.start(request)
            transferTask = started.task
            return started
        }
        let task = try XCTUnwrap(transferTask)
        defer { task.cancel() }
        let failed = try XCTUnwrap(model.downloads.first)
        let parent = failed.batchID
        XCTAssertEqual(model.downloads.map(\.selection), selections)
        try await eventually {
            guard let running = jobs.active.first(where: { $0.batchID == parent }),
                running.itemOutcomes.count == 2, case .failed = running.itemOutcomes[0]
            else { return false }
            return running.itemOutcomes[1] == nil
        }
        if !retryFirst {
            try Data().write(to: release)
            _ = await task.value
            try await eventually { model.downloads.first?.outcome != nil }
            XCTAssertEqual(jobs.retryableIndices(parent), [0])
            XCTAssertTrue(NSApp.windows.contains { $0.delegate === activity && $0.isVisible })
        }
        try Data().write(to: retry)
        if fromActivity {
            let wait = directory.appending(path: "wait")
            try Data().write(to: wait)
            jobs.retry(parent)
            XCTAssertNil(model.downloads.first?.outcome)
            try await eventually {
                guard let row = model.downloads.first else { return false }
                return model.status(of: row, progress: view.progress(row.batchID))
                    == .running(.downloading, fraction: nil)
            }
            model.retry(failed.id, progress: view.progress(parent), view.start)
            if cancelRetry {
                let running = try XCTUnwrap(jobs.active.first)
                XCTAssertNotEqual(running.batchID, parent)
                jobs.cancel(running.id)
                try await eventually { model.downloads.first?.outcome == .failed(.cancelled) }
                let cancelled = try XCTUnwrap(model.downloads.first)
                XCTAssertEqual(model.status(of: cancelled, progress: nil), .cancelled)
                XCTAssertFalse(model.canRetry(cancelled, progress: nil))
                XCTAssertFalse(jobs.canRetry(parent))
                XCTAssertTrue(jobs.downloadSessions.isEmpty)
                XCTAssertFalse(jobs.hasActivity)
                activity.show(activating: false)
                XCTAssertFalse(NSApp.windows.contains { $0.delegate === activity && $0.isVisible })
                await panels.closeFeatureWindows()
                return
            }
            try FileManager.default.removeItem(at: wait)
        } else {
            model.retry(failed.id, progress: view.progress(parent), view.start)
        }
        XCTAssertNotEqual(model.downloads.first?.batchID, parent)
        XCTAssertFalse(jobs.canRetry(parent))
        jobs.retry(parent)
        try await eventually { model.downloads.first?.outcome != nil }
        guard case .succeeded = model.downloads.first?.outcome else { return XCTFail("Retry failed") }
        let row = try XCTUnwrap(model.downloads.first)
        XCTAssertEqual(row.id, failed.id)
        XCTAssertEqual(model.status(of: row, progress: nil), .done([directory.appending(path: "first.mp4")]))
        XCTAssertEqual(row.receipt?.dimensions, MediaVideoDimensions(width: 640, height: 360))
        XCTAssertEqual(row.receipt?.videoCodec, "h264")
        if retryFirst {
            XCTAssertEqual(jobs.active.map(\.batchID), [parent])
            XCTAssertEqual(jobs.resolvedIndices[parent], [0])
            try Data().write(to: release)
        }
        let original = await task.value
        guard case .succeeded = original?.outcomes.last else { return XCTFail("Second transfer failed") }
        XCTAssertTrue(jobs.downloadSessions.isEmpty)
        XCTAssertTrue(jobs.resolvedIndices.isEmpty)
        XCTAssertTrue(jobs.active.isEmpty)
        XCTAssertEqual(jobs.completed.count, 2)
        XCTAssertFalse(banners.contains { $0.contains("failed") })
        if retryFirst {
            XCTAssertFalse(NSApp.windows.contains { $0.delegate === activity })
            XCTAssertEqual(jobs.completed.first?.hasFailures, false)
        }
        activity.show(activating: false)
        XCTAssertFalse(NSApp.windows.contains { $0.delegate === activity && $0.isVisible })
        await panels.closeFeatureWindows()
    }

    func testActivityDownloadDecisionsUpdateOnlyTheirOwnRows() async throws {
        let directory = try workspace()
        let transfer = """
            for page; do :; done
            receipt=$(printf '{"id":"fixture","title":"%s","webpage_url":"%s"}' "$(basename "$page")" "$page")
            case " $* " in
              *" --skip-download "*) echo "$receipt" ;;
              *) echo "$receipt" > selected.json; echo video > download.mp4 ;;
            esac
            """
        let video = #"{"codec_type":"video","codec_name":"h264","nb_read_packets":"1","width":720,"height":480}"#
        let audio = #"{"codec_type":"audio","codec_name":"aac","nb_read_packets":"1"}"#
        let probe = """
            case "$*" in
              *converted.mp4*) echo '{"streams":[\(video),\(audio)]}' ;;
              *) echo '{"streams":[\(video),{"codec_type":"subtitle"}]}' ;;
            esac
            """
        let conversion = """
            test ! -e '\(directory.path)/fail' || exit 1
            case "$*" in *download.mp4*) echo converted > converted.mp4;; esac
            """
        for (name, script) in ["python3": transfer, "qjs": "exit 0", "ffprobe": probe, "ffmpeg": conversion] {
            let executable = directory.appending(path: name)
            try Data("#!/bin/sh\n\(script)\n".utf8).write(to: executable)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        }
        let (jobs, activity, store) = try makeActivity(in: directory)
        let panels = makePanels(jobs: jobs, store: store, in: directory)
        panels.showMediaDownload(directory, tools: try MediaDownloadTools(directory: directory))
        let view = try XCTUnwrap(visiblePanel(MediaDownloadView.self))
        let model = view.model
        let names = ["decline", "approve", "fail", "dismiss"]
        model.urls = names.map { "https://example.com/\($0)" }.joined(separator: " ")
        model.analyze()
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.sources.map(\.title), names)
        model.format = .mp4
        model.download(view.start)
        let parent = try XCTUnwrap(model.downloads.first?.batchID)
        try await eventually { jobs.downloadSessions[parent]?.pending == [0, 1, 2, 3] }
        func status(_ index: Int) -> MediaDownloadModel.DownloadStatus {
            let row = model.downloads[index]
            return model.status(of: row, progress: view.progress(row.batchID))
        }
        try await eventually { model.downloads.allSatisfy { $0.outcome != nil } }
        XCTAssertEqual(names.indices.map(status), Array(repeating: .decision, count: 4))
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        XCTAssertFalse(activity.windowShouldClose(panel))
        XCTAssertEqual(status(0), .decision)
        activity.show(activating: false)
        jobs.resolveDownloads(parent, indices: [0], approve: false)
        XCTAssertEqual(status(0), .cancelled)
        jobs.resolveDownloads(parent, indices: [1], approve: true)
        XCTAssertEqual(status(1), .queued)
        let output = directory.appending(path: "approve.mp4")
        try await eventually { status(1) == .done([output]) }
        XCTAssertEqual(try String(contentsOf: output, encoding: .utf8), "converted\n")
        let approved = model.downloads[1]
        XCTAssertEqual(approved.selection.source.title, "approve")
        XCTAssertEqual(approved.receipt?.dimensions, MediaVideoDimensions(width: 720, height: 480))
        XCTAssertEqual(approved.receipt?.videoCodec, "h264")
        XCTAssertEqual(approved.receipt?.audioCodec, "aac")
        try Data().write(to: directory.appending(path: "fail"))
        jobs.resolveDownloads(parent, indices: [2], approve: true)
        try await eventually {
            if case .failed = status(2) { return true }
            return false
        }
        let failure = model.downloads[2].batchID
        XCTAssertTrue(jobs.canRetry(failure))
        XCTAssertEqual(status(3), .decision)
        activity.dismissBatch(parent)
        XCTAssertEqual(status(3), .cancelled)
        XCTAssertEqual(status(1), .done([output]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appending(path: "dismiss.mp4").path))
        activity.dismissBatch(failure)
        XCTAssertFalse(panel.isVisible)
    }

    func testEncodingPanelConvertsAmbiguousInputWithoutLeavingAnActivityFailure() async throws {
        let directory = try workspace()
        let source = directory.appending(path: "ambiguous.txt")
        try Data([0xA4, 0xA2]).write(to: source)
        let (jobs, activity, store) = try makeActivity(in: directory)
        store.settings.outputMode = .newFile
        _ = makePanels(jobs: jobs, store: store, in: directory)
        let parent = await jobs.run(
            OperationRequest(op: .textEncoding, options: .text(.encoding(.utf8, source: nil)), inputs: [source])
        ).value
        XCTAssertEqual(parent?.outcomes, [.failed(.invalidInput(.textEncodingUndetected))])
        let prompt = try XCTUnwrap(visiblePanel(EncodingPanel.self))
        XCTAssertEqual(prompt.file, source)
        XCTAssertNil(jobs.promptOrigin)
        prompt.run(.eucJP)
        try await eventually { jobs.completed.count == 1 }
        XCTAssertEqual(jobs.completed.first?.hasFailures, false)
        let records = await jobs.engine.history.records
        let path = try XCTUnwrap(records.last?.outputPaths.first)
        XCTAssertEqual(try String(contentsOf: URL(filePath: path), encoding: .utf8), "あ")
        XCTAssertTrue(jobs.sessions.isEmpty)
        activity.show(activating: false)
        XCTAssertFalse(NSApp.windows.contains { $0.delegate === activity && $0.isVisible })
    }

    func testPasswordPanelRecoversFromWrongPasswordWithoutLeavingAnActivityFailure() async throws {
        let directory = try workspace()
        let archive = directory.appending(path: "locked.zip")
        let note = directory.appending(path: "note.txt")
        let contents = Data("Archive contents".utf8)
        try contents.write(to: note)
        let writer = Process()
        writer.executableURL = URL(filePath: "/usr/bin/zip")
        writer.arguments = ["-q", "-j", "-P", "fixture-password", archive.path, note.path]
        try writer.run()
        writer.waitUntilExit()
        XCTAssertEqual(writer.terminationStatus, 0)
        let (jobs, activity, store) = try makeActivity(in: directory)
        _ = makePanels(jobs: jobs, store: store, in: directory)
        let parent = await jobs.run(
            OperationRequest(op: .archiveExtract, options: .archive(.extract(password: nil)), inputs: [archive])
        ).value
        XCTAssertEqual(parent?.outcomes, [.failed(.invalidInput(.passwordRequired))])
        let prompt = try XCTUnwrap(visiblePanel(PasswordPanel.self))
        XCTAssertEqual(prompt.archives, [archive])
        XCTAssertFalse(prompt.wasWrong)
        prompt.run("incorrect", false)
        try await eventually { self.visiblePanel(PasswordPanel.self)?.wasWrong == true }
        let second = try XCTUnwrap(visiblePanel(PasswordPanel.self))
        XCTAssertTrue(second.wasWrong)
        XCTAssertNil(jobs.promptOrigin)
        second.run("fixture-password", true)
        try await eventually { jobs.completed.count == 1 }
        XCTAssertEqual(jobs.completed.first?.hasFailures, false)
        XCTAssertEqual(try Data(contentsOf: directory.appending(path: "locked/note.txt")), contents)
        XCTAssertTrue(jobs.sessions.isEmpty)
        activity.show(activating: false)
        XCTAssertFalse(NSApp.windows.contains { $0.delegate === activity && $0.isVisible })
    }

    func testEncodingPromptOwnsTheQuestionUntilSubmissionOrCancellation() async throws {
        let directory = try workspace()
        let source = directory.appending(path: "ambiguous.txt")
        try Data([0xA4, 0xA2]).write(to: source)
        var notices: [String] = []
        let (jobs, activity, store) = try makeActivity(in: directory) { request, completion in
            notices.append(request.content.body)
            completion(nil)
        }
        store.settings.outputMode = .newFile
        let request = OperationRequest(
            op: .textEncoding, options: .text(.encoding(.utf8, source: nil)), inputs: [source])
        var captured: JobCenter.RetryOrigin?
        jobs.askAgain = { [weak jobs] _, files, reason in
            XCTAssertEqual(files, [source])
            XCTAssertEqual(reason, .textEncodingUndetected)
            captured = jobs?.promptOrigin
            return true
        }
        for submit in [false, true] {
            let outcome = await jobs.run(request).value
            let parent = try XCTUnwrap(outcome)
            XCTAssertEqual(parent.outcomes, [.failed(.invalidInput(.textEncodingUndetected))])
            let origin = try XCTUnwrap(captured)
            XCTAssertEqual(origin, JobCenter.RetryOrigin(parentBatchID: parent.batchID, itemIndices: [0]))
            XCTAssertNil(jobs.promptOrigin)
            XCTAssertTrue(jobs.sessions.isEmpty)
            XCTAssertTrue(jobs.resolvedIndices.isEmpty)
            XCTAssertTrue(notices.isEmpty)
            activity.show(activating: false)
            XCTAssertFalse(NSApp.windows.contains { $0.delegate === activity })
            if !submit { continue }
            let chosen = OperationRequest(
                op: .textEncoding, options: .text(.encoding(.utf8, source: .eucJP)), inputs: [source])
            let child = await jobs.run(chosen, retryOrigin: origin).value
            guard case .succeeded = child?.outcomes.first else { return XCTFail("Encoding failed") }
            XCTAssertEqual(notices, ["1 done"])
            XCTAssertTrue(jobs.sessions.isEmpty)
            XCTAssertTrue(jobs.resolvedIndices.isEmpty)
        }
        let missing = directory.appending(path: "missing.txt")
        let mixed = await jobs.run(
            OperationRequest(op: .textEncoding, options: request.options, inputs: [missing, source])
        ).value
        let retained = try XCTUnwrap(mixed)
        XCTAssertEqual(captured, JobCenter.RetryOrigin(parentBatchID: retained.batchID, itemIndices: [1]))
        XCTAssertEqual(jobs.remainingIndices(retained), [0])
        let result = jobs.activityResult(for: retained)
        XCTAssertTrue(result.isFailure)
        XCTAssertEqual(result.itemCount, 1)
        XCTAssertFalse(result.details.contains(source.lastPathComponent))
        activity.dismissBatch(retained.batchID)
        XCTAssertTrue(jobs.sessions.isEmpty)
        XCTAssertTrue(jobs.resolvedIndices.isEmpty)

        jobs.askAgain = { _, _, _ in false }
        let refused = await jobs.run(request).value
        let failed = try XCTUnwrap(refused)
        XCTAssertNotNil(jobs.sessions[failed.batchID])
        XCTAssertTrue(NSApp.windows.contains { $0.delegate === activity && $0.isVisible })
        activity.dismissBatch(failed.batchID)
    }

    func testRealFailuresStayDistinctFromQuestionsAndRetryFailedSkipsQuestions() async throws {
        let directory = try workspace()
        let timecoded = try await timecodedClip(in: directory)
        let broken = try brokenMovie(in: directory)
        let (jobs, activity, store) = try makeActivity(in: directory)
        store.settings.outputMode = .newFile
        let options = try XCTUnwrap(
            OperationPlanner.options(for: .videoConvert, preset: "mp4", settings: store.planning))
        let outcome = await jobs.run(
            OperationRequest(op: .videoConvert, options: options, inputs: [broken, timecoded])
        ).value
        let first = try XCTUnwrap(outcome)
        let session = try XCTUnwrap(jobs.sessions[first.batchID])
        XCTAssertEqual(session.failedIndices, [0], "Retry Failed covers the real failure only")

        let result = ActivityResult(first, awaitingConsent: session)
        XCTAssertEqual(result.problems.count, 1)
        XCTAssertTrue(result.isFailure)
        XCTAssertEqual(result.confirmations.map(\.file), ["timecoded.mov"])
        XCTAssertEqual(result.statusText, "Finished with 1 problem.")
        XCTAssertEqual(result.summary, "Finished with 1 problem. 1 file needs your confirmation.")
        let completed = try XCTUnwrap(jobs.completed.first)
        XCTAssertTrue(completed.hasFailures)
        XCTAssertTrue(completed.summary.body.hasPrefix("0 done and 1 failed\n"))
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        let retried = try await continueAndWait(first.batchID, jobs: jobs)
        guard case .succeeded = retried.outcome.outcomes.first else {
            return XCTFail("the confirmed file should succeed")
        }
        XCTAssertEqual(jobs.remainingIndices(first), [0])
        XCTAssertTrue(jobs.canRetry(first.batchID))
        XCTAssertFalse(jobs.canContinueWithoutStreams(first.batchID))
        XCTAssertTrue(panel.isVisible)
        XCTAssertFalse(activity.windowShouldClose(panel))
        XCTAssertTrue(jobs.sessions.isEmpty)
        XCTAssertFalse(panel.isVisible)
    }

    func testClosingMixedResultKeepsOnlyTheUnansweredQuestion() async throws {
        let directory = try workspace()
        let timecoded = try await timecodedClip(in: directory)
        let broken = try brokenMovie(in: directory)
        let (jobs, activity, store) = try makeActivity(in: directory)
        store.settings.outputMode = .newFile
        let result = await jobs.run(
            OperationRequest(op: .videoConvert, options: .video(.convert(.mp4)), inputs: [broken, timecoded])
        ).value
        let outcome = try XCTUnwrap(result)
        XCTAssertEqual(jobs.retryableIndices(outcome.batchID), [0])
        XCTAssertTrue(jobs.canContinueWithoutStreams(outcome.batchID))
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        XCTAssertFalse(activity.windowShouldClose(panel))
        XCTAssertFalse(jobs.canRetry(outcome.batchID))
        XCTAssertEqual(jobs.remainingIndices(outcome), [1])
        let remaining = jobs.activityResult(for: outcome)
        XCTAssertEqual(remaining.status, .awaitingConfirmation)
        XCTAssertEqual(remaining.confirmations.map(\.file), ["timecoded.mov"])
        XCTAssertTrue(remaining.problems.isEmpty)
        XCTAssertFalse(remaining.details.contains("broken.mov"))
        activity.show(activating: false)
        XCTAssertTrue(panel.isVisible)
        let retry = try await continueAndWait(outcome.batchID, jobs: jobs)
        XCTAssertEqual(retry.request.inputs, [timecoded])
        guard case .succeeded = retry.outcome.outcomes.first else { return XCTFail("Continuation failed") }
        XCTAssertFalse(panel.isVisible)
        XCTAssertTrue(jobs.sessions.isEmpty)
    }

    func testFailedRetryAtCapacityReplacesParentWithoutEvictingAnotherFailure() async throws {
        let directory = try workspace()
        let broken = try brokenMovie(in: directory)
        let (jobs, activity, _) = try makeActivity(in: directory)
        let request = OperationRequest(op: .videoConvert, options: .video(.convert(.mp4)), inputs: [broken])
        var ids: [UUID] = []
        for _ in 0..<20 {
            let result = await jobs.run(request).value
            ids.append(try XCTUnwrap(result?.batchID))
        }
        XCTAssertEqual(Set(jobs.sessions.keys), Set(ids))
        let parent = try XCTUnwrap(ids.last)
        XCTAssertTrue(jobs.canRetry(parent))
        jobs.retry(parent)
        try await eventually { jobs.sessions[parent] == nil }
        XCTAssertEqual(jobs.sessions.count, 20)
        XCTAssertTrue(Set(ids.dropLast()).isSubset(of: jobs.sessions.keys))
        let replacement = try XCTUnwrap(Set(jobs.sessions.keys).subtracting(ids).first)
        XCTAssertTrue(jobs.canRetry(replacement))
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        XCTAssertFalse(activity.windowShouldClose(panel))
        XCTAssertTrue(jobs.sessions.isEmpty)
    }

    func testUnansweredQuestionSurvivesTheLimitUntilItsRemainingFailureBecomesEvictable() async throws {
        let directory = try workspace()
        let timecoded = try await timecodedClip(in: directory)
        let broken = try brokenMovie(in: directory)
        let (jobs, activity, store) = try makeActivity(in: directory)
        store.settings.outputMode = .newFile
        let outcome = await jobs.run(
            OperationRequest(op: .videoConvert, options: .video(.convert(.mp4)), inputs: [broken, timecoded])
        ).value
        let parent = try XCTUnwrap(outcome)
        XCTAssertEqual(jobs.retryableIndices(parent.batchID), [0])
        XCTAssertTrue(jobs.canContinueWithoutStreams(parent.batchID))
        for _ in 0..<20 {
            let batch = JobCenter.ActiveBatch(
                id: UUID(), batchID: UUID(), operation: .videoConvert, fileNames: ["bad.mov"])
            activity.started(batch)
            let failure = BatchOutcome(
                batchID: batch.batchID, operation: batch.operation, inputs: [[broken]],
                outcomes: [.failed(.encodeFailed("fixture"))],
                clipboardText: nil, reportText: nil, record: nil, historyFailed: false, details: [ItemDetails()])
            XCTAssertTrue(activity.finished(batch, outcome: failure))
        }
        XCTAssertTrue(jobs.canContinueWithoutStreams(parent.batchID))
        let child = try await continueAndWait(parent.batchID, jobs: jobs)
        guard case .succeeded = child.outcome.outcomes.first else { return XCTFail("Consent failed") }
        XCTAssertNil(jobs.sessions[parent.batchID])
        XCTAssertNil(jobs.resolvedIndices[parent.batchID])
        let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
        XCTAssertFalse(activity.windowShouldClose(panel))
    }

    func testConsentedReplaceUndoRestoresTheOriginalWithItsTimecode() async throws {
        let directory = try workspace()
        let timecoded = try await timecodedClip(in: directory)
        let original = try Data(contentsOf: timecoded)
        let (jobs, activity, store) = try makeActivity(in: directory)
        store.settings.outputMode = .replace
        let first = try await runSpeed([timecoded], jobs: jobs, settings: store.planning)
        let session = try XCTUnwrap(jobs.sessions[first.batchID])
        XCTAssertEqual(
            UserMessages.streamOmissionConsequence(
                files: ActivityResult(first, awaitingConsent: session).confirmations.map(\.file),
                replacesOriginals: session.replacesOriginals),
            "If you continue, “timecoded.mov” is replaced. The original moves to the Trash, and you can undo this.")

        let retried = try await continueAndWait(first.batchID, jobs: jobs)
        guard case .succeeded = retried.outcome.outcomes.first else {
            return XCTFail("consented replace failed: \(retried.outcome.outcomes)")
        }
        XCTAssertNotEqual(try Data(contentsOf: timecoded), original)
        let rotated = try await AVURLAsset(url: timecoded).loadTracks(withMediaType: .timecode)
        XCTAssertTrue(rotated.isEmpty)

        jobs.undo(retried.outcome.batchID)
        try await eventually { (try? Data(contentsOf: timecoded)) == original }
        let restored = try await AVURLAsset(url: timecoded).loadTracks(withMediaType: .timecode)
        XCTAssertEqual(restored.count, 1)
        activity.dismissBatch(first.batchID)
    }

    func testSaveWithoutItContinuesNewFilesUnaskedAndReportsLikeAManualConsent() async throws {
        var reports: [(summary: BatchSummary, warnings: [String])] = []
        for choice in [Engine.Settings.UnpreservedStreamsChoice.ask, .omitFromNewFiles] {
            let directory = try workspace()
            let source = try await timecodedClip(in: directory)
            let clips = try (1...3).map { index in
                let clip = directory.appending(path: "clip-\(index).mov")
                try FileManager.default.copyItem(at: source, to: clip)
                return clip
            }
            let original = try Data(contentsOf: source)
            try FileManager.default.removeItem(at: source)
            let (jobs, activity, store) = try makeActivity(in: directory)
            store.settings.unpreservedStreams = choice
            let first = try await runSpeed(clips, jobs: jobs, settings: store.planning)
            let outcome: BatchOutcome
            if choice == .ask {
                XCTAssertTrue(jobs.canContinueWithoutStreams(first.batchID))
                outcome = try await continueAndWait(first.batchID, jobs: jobs).outcome
            } else {
                XCTAssertFalse(jobs.canContinueWithoutStreams(first.batchID))
                XCTAssertEqual(jobs.completed.count, 1)
                outcome = first
            }
            XCTAssertEqual(outcome.inputs, clips.map { [$0] })
            XCTAssertEqual(outcome.outcomes.count, 3)
            for (clip, result) in zip(clips, outcome.outcomes) {
                guard case .succeeded(let outputs, let warnings) = result else {
                    return XCTFail("expected successful conversion: \(result)")
                }
                XCTAssertEqual(outputs.count, 1)
                XCTAssertEqual(warnings, [.streamsOmitted([.timecode])])
                XCTAssertEqual(try Data(contentsOf: clip), original)
            }
            reports.append((BatchSummary(outcome), ActivityResult(outcome).warnings.map(\.summary)))
            activity.dismissBatch(first.batchID)
        }
        XCTAssertEqual(reports[1].summary.title, reports[0].summary.title)
        XCTAssertEqual(reports[1].summary.body, reports[0].summary.body)
        XCTAssertEqual(reports[1].summary.details, reports[0].summary.details)
        XCTAssertEqual(reports[1].warnings, reports[0].warnings)
        XCTAssertEqual(reports[1].warnings, ["3 files: Left out, as you confirmed: timecode."])
    }

    func testMixedAutomaticOmissionShowsFailuresEvenAfterClosingProgressWithoutDuplicateBanner() async throws {
        for closesWindow in [false, true] {
            let directory = try workspace()
            let timecoded = try await timecodedClip(in: directory)
            let plain = directory.appending(path: "plain.mov")
            try FileManager.default.copyItem(at: try fixture(), to: plain)
            let broken = directory.appending(path: "broken.mov")
            try (Data([0, 0, 0, 0x14]) + Data("ftypqt  ".utf8) + Data(repeating: 0, count: 2_048)).write(to: broken)
            var notifications: [UNNotificationRequest] = []
            let (jobs, activity, store) = try makeActivity(in: directory) { request, completion in
                notifications.append(request)
                completion(nil)
            }
            store.settings.unpreservedStreams = .omitFromNewFiles
            var starts = 0
            var finishes: [ActivityResult] = []
            jobs.onStart = { [weak activity] batch in
                guard let activity else { return XCTFail("missing Activity") }
                starts += 1
                activity.started(batch)
                if closesWindow {
                    activity.show(activating: false)
                    guard let panel = NSApp.windows.first(where: { $0.delegate === activity }) else {
                        return XCTFail("missing progress panel")
                    }
                    XCTAssertFalse(activity.windowShouldClose(panel))
                    XCTAssertFalse(panel.isVisible)
                }
            }
            jobs.showsFinished = { [weak jobs, weak activity] batch, outcome in
                guard let jobs, let activity else { return false }
                finishes.append(ActivityResult(outcome, awaitingConsent: jobs.sessions[outcome.batchID]))
                return activity.finished(batch, outcome: outcome)
            }
            let finished = await jobs.run(
                OperationRequest(
                    op: .videoConvert, options: .video(.convert(.mp4)), inputs: [plain, timecoded, broken])
            ).value
            let outcome = try XCTUnwrap(finished)
            XCTAssertEqual(starts, 1)
            XCTAssertEqual(jobs.completed.count, 1)
            XCTAssertEqual(finishes.count, 1)
            XCTAssertEqual(finishes.first?.status, .problems)
            XCTAssertEqual(finishes.first?.confirmations.count, 0)
            XCTAssertEqual(finishes.first?.problems.count, 1)
            XCTAssertEqual(
                finishes.first?.warnings.map(\.summary),
                ["“timecoded.mov”: Left out, as you confirmed: timecode."])
            guard case .succeeded(_, []) = outcome.outcomes[0],
                case .succeeded(_, [.streamsOmitted([.timecode])]) = outcome.outcomes[1],
                case .failed = outcome.outcomes[2]
            else { return XCTFail("unexpected mixed outcome: \(outcome.outcomes)") }
            XCTAssertTrue(notifications.isEmpty)
            let panel = try XCTUnwrap(NSApp.windows.first { $0.delegate === activity })
            XCTAssertTrue(panel.isVisible)
            XCTAssertTrue(BatchSummary(outcome).body.hasPrefix("2 done, 1 failed, and 1 note"))
            XCTAssertTrue(outcome.record?.canUndo == true)
            XCTAssertEqual(outcome.record?.items.count, 2)
            XCTAssertTrue(jobs.sessions.values.allSatisfy { !$0.canRetryOmittingStreams })
            XCTAssertTrue(jobs.active.isEmpty)
            activity.show(activating: false)
            XCTAssertFalse(jobs.sessions.values.contains { $0.canRetryOmittingStreams })
            activity.dismissBatch(outcome.batchID)
            XCTAssertFalse(panel.isVisible)
            XCTAssertTrue(jobs.sessions.isEmpty)
        }
    }

    func testAutomaticOmissionKeepsSuccessAndSkipCountsInOneNotification() async throws {
        for skipsPlain in [false, true] {
            let directory = try workspace()
            let timecoded = try await timecodedClip(in: directory)
            let plain = directory.appending(path: skipsPlain ? "plain.mp4" : "plain.mov")
            try FileManager.default.copyItem(at: try fixture(), to: plain)
            var notifications: [UNNotificationRequest] = []
            let (jobs, activity, store) = try makeActivity(in: directory) { request, completion in
                notifications.append(request)
                completion(nil)
            }
            store.settings.unpreservedStreams = .omitFromNewFiles
            let finished = await jobs.run(
                OperationRequest(
                    op: .videoConvert, options: .video(.convert(.mp4)), inputs: [plain, timecoded])
            ).value
            let outcome = try XCTUnwrap(finished)
            XCTAssertEqual(jobs.completed.count, 1)
            XCTAssertEqual(notifications.count, 1)
            let content = try XCTUnwrap(notifications.first?.content)
            XCTAssertEqual(content.title, "Convert")
            XCTAssertEqual(content.categoryIdentifier, "batch")
            XCTAssertTrue(content.body.hasPrefix(skipsPlain ? "1 done, 1 skipped, and 1 note" : "2 done and 1 note"))
            XCTAssertEqual(outcome.record?.items.count, skipsPlain ? 1 : 2)
            XCTAssertEqual(ActivityResult(outcome).confirmations.count, 0)
            XCTAssertEqual(
                ActivityResult(outcome).warnings.map(\.summary),
                ["“timecoded.mov”: Left out, as you confirmed: timecode."])
            XCTAssertTrue(jobs.sessions.isEmpty)
            activity.show(activating: false)
            XCTAssertFalse(NSApp.windows.contains { $0.delegate === activity && $0.isVisible })
        }
    }

    func testReplaceAlwaysAsksAndAskKeepsAsking() async throws {
        let cases: [(Engine.Settings.UnpreservedStreamsChoice, Engine.Settings.OutputMode)] = [
            (.omitFromNewFiles, .replace), (.ask, .newFile), (.ask, .replace),
        ]
        for (choice, mode) in cases {
            let directory = try workspace()
            let clip = try await timecodedClip(in: directory)
            let original = try Data(contentsOf: clip)
            let (jobs, activity, store) = try makeActivity(in: directory)
            store.settings.unpreservedStreams = choice
            store.settings.outputMode = mode

            let first = try await runSpeed([clip], jobs: jobs, settings: store.planning)
            XCTAssertNotNil(jobs.sessions[first.batchID])
            XCTAssertTrue(jobs.canContinueWithoutStreams(first.batchID), "\(choice), \(mode) asks")
            XCTAssertEqual(Array(jobs.sessions.keys), [first.batchID], "nothing was resubmitted")
            XCTAssertEqual(try Data(contentsOf: clip), original)
            XCTAssertEqual(try files(in: directory), ["engine", "timecoded.mov"])
            activity.dismissBatch(first.batchID)
        }
    }

    func testChangedInputStopsInJobCenterAndActivityWithoutAskingOrWriting() async throws {
        for hasTimecode in [false, true] {
            let directory = try workspace()
            let clip = try await timecodedClip(in: directory)
            let replacement = hasTimecode ? try await timecodedClip(in: workspace()) : try fixture()
            let replacementBytes = try Data(contentsOf: replacement)
            let (jobs, activity, store) = try makeActivity(in: directory)
            store.settings.unpreservedStreams = .omitFromNewFiles
            let request = OperationRequest(
                op: .videoConvert, options: .video(.convert(.mp4)), inputs: [clip],
                unpreservedStreams: .omitFromNewFiles)
            let planned = OperationPlanner.batch(for: request, settings: store.planning)
            let work = try XCTUnwrap(planned.items.first)
            let calls = Mutex(0)
            var intercepted = WorkItem(inputs: work.inputs, lane: work.lane) { context in
                calls.withLock { $0 += 1 }
                do {
                    return try await work.body(context)
                } catch EngineError.invalidInput(.unpreservedStreams(let streams)) {
                    try FileManager.default.removeItem(at: clip)
                    try FileManager.default.copyItem(at: replacement, to: clip)
                    throw EngineError.invalidInput(.unpreservedStreams(streams))
                }
            }
            intercepted.unpreservedStreams = work.unpreservedStreams
            intercepted.newFileNaming = work.newFileNaming
            intercepted.omissionOptions = work.omissionOptions
            var alerts: [String] = []
            var shown: [ActivityResult] = []
            jobs.presentFailure = { _, message, _ in alerts.append(message) }
            jobs.showsFinished = { [weak jobs, weak activity] batch, outcome in
                guard let jobs, let activity else { return false }
                shown.append(ActivityResult(outcome, awaitingConsent: jobs.sessions[outcome.batchID]))
                return activity.finished(batch, outcome: outcome)
            }
            let finished = await jobs.run(
                batch: Batch(operation: .videoConvert, items: [intercepted]), settings: store.planning
            ).value
            let outcome = try XCTUnwrap(finished)
            XCTAssertEqual(outcome.outcomes, [.skipped(.changedSinceScan)])
            XCTAssertEqual(calls.withLock { $0 }, 1)
            XCTAssertEqual(jobs.completed.count, 1)
            XCTAssertTrue(jobs.active.isEmpty)
            XCTAssertTrue(alerts.isEmpty)
            XCTAssertEqual(shown.count, 1)
            XCTAssertEqual(shown.first?.status, .problems)
            XCTAssertEqual(shown.first?.statusText, "Finished — 1 skipped.")
            XCTAssertEqual(shown.first?.skipped, 1)
            XCTAssertEqual(shown.first?.confirmations.count, 0)
            XCTAssertEqual(shown.first?.warnings.count, 0)
            XCTAssertFalse(shown.first?.isFailure == true)
            XCTAssertFalse(jobs.canContinueWithoutStreams(outcome.batchID))
            XCTAssertTrue(jobs.sessions.values.allSatisfy { !$0.canRetryOmittingStreams })
            XCTAssertNil(outcome.record)
            XCTAssertEqual(try Data(contentsOf: clip), replacementBytes)
            XCTAssertEqual(try files(in: directory), ["engine", "timecoded.mov"])
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: directory.appending(path: "engine/staging.json").path))
            activity.show(activating: false)
            activity.dismissBatch(outcome.batchID)
        }
    }

    func testEnglishConsentTextIsSpecificAndPlain() throws {
        XCTAssertEqual(
            UserMessages.streamsStatement(file: "a.mov", streams: [.timecode]),
            "“a.mov” contains timecode, which MacEase can’t carry over.")
        XCTAssertEqual(
            UserMessages.streamsStatement(file: "b.mkv", streams: [.audio, .subtitle]),
            "“b.mkv” contains extra audio and subtitles, which MacEase can’t carry over.")
        XCTAssertEqual(
            UserMessages.consequence(of: .timecode),
            "Timecode: editing apps use it to line up clips. Leaving it out doesn’t affect picture or sound.")
        XCTAssertEqual(UserMessages.consequence(of: .audio), "Extra audio: only the first audio track is kept.")
        XCTAssertEqual(UserMessages.confirmationCount(1), "1 file needs your confirmation.")
        XCTAssertEqual(UserMessages.confirmationCount(6), "6 files need your confirmation.")
        XCTAssertEqual(UserMessages.continueWithout([.timecode]), "Continue Without Timecode")
        XCTAssertEqual(
            UserMessages.continueWithout([.subtitle, .timecode]), "Continue Without Subtitles and Timecode")
        XCTAssertEqual(UserMessages.continueWithout([.subtitle, .timecode, .chapter]), "Continue Without Them")
        XCTAssertEqual(
            UserMessages.streamOmissionConsequence(files: ["a.mov"], replacesOriginals: false),
            "If you continue, a new file is made and “a.mov” stays as it is.")
        XCTAssertEqual(
            UserMessages.streamOmissionConsequence(files: ["a.mov", "b.mov"], replacesOriginals: true),
            "If you continue, these 2 files are replaced. The originals move to the Trash, and you can undo this.")
        XCTAssertEqual(
            UserMessages.streamOmissionConsequence(files: ["a.mov", "b.mov"], replacesOriginals: false),
            "If you continue, new files are made and the originals stay as they are.")
        XCTAssertEqual(
            UserMessages.continuedWithout([.timecode]), "Continued without timecode. The new result is below.")
        XCTAssertEqual(UserMessages.describe(.streamsOmitted([.timecode])), "Left out, as you confirmed: timecode.")
        XCTAssertEqual(
            UserMessages.describe(.invalidInput(.unpreservedStreams([.timecode, .chapter])), file: "clip.mov"),
            "Couldn’t process “clip.mov”: it contains timecode and chapters, which MacEase can’t carry over. Nothing was changed."
        )

        let directory = try workspace()
        let files = try ["a.mov", "Interview B-roll.mov"].map { name in
            let url = directory.appending(path: name)
            try Data("video".utf8).write(to: url)
            return StreamConsentRequest.File(
                url: url, omission: StreamOmission(stamp: try MediaSourceStamp(url: url), streams: [.timecode]))
        }
        let single = StreamConsentRequest(purpose: .open, files: [files[0]])
        XCTAssertEqual(single.title, "Open “a.mov” without timecode?")
        XCTAssertEqual(
            single.message,
            """
            “a.mov” contains timecode, which MacEase can’t carry over.

            Timecode: editing apps use it to line up clips. Leaving it out doesn’t affect picture or sound.

            Opening doesn’t change “a.mov”.
            """)
        XCTAssertEqual(single.actionTitle, "Open Without Timecode")
        let batch = StreamConsentRequest(purpose: .proceed, files: files)
        XCTAssertEqual(batch.title, "Continue without timecode?")
        XCTAssertEqual(
            batch.message,
            """
            These files contain content MacEase can’t carry over:
            “a.mov”: timecode
            “Interview B-roll.mov”: timecode

            Timecode: editing apps use it to line up clips. Leaving it out doesn’t affect picture or sound.

            Your originals stay as they are.
            """)
        XCTAssertEqual(batch.actionTitle, "Continue Without Timecode")
        XCTAssertEqual(
            StreamConsentRequest(purpose: .add(files.map(\.url)), files: files).title,
            "Add 2 videos without content MacEase can’t carry over?")
    }

    func testJapaneseConsentTextIsTranslated() throws {
        let japanese = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
        func ja(_ key: String) -> String { japanese.localizedString(forKey: key, value: nil, table: nil) }
        XCTAssertEqual(
            String(format: ja("“%@” contains %@, which MacEase can’t carry over."), "a.mov", ja("timecode")),
            "“a.mov”にはタイムコードが含まれていますが、MacEaseでは引き継げません。")
        XCTAssertEqual(
            ja("Timecode: editing apps use it to line up clips. Leaving it out doesn’t affect picture or sound."),
            "タイムコード：編集アプリがクリップの位置合わせに使う情報です。省いても映像とオーディオには影響しません。")
        XCTAssertEqual(ja("Extra audio: only the first audio track is kept."), "2本目以降のオーディオトラック：最初のオーディオトラックだけが残ります。")
        XCTAssertEqual(ja("Subtitles: they can no longer be turned on during playback."), "字幕：再生中に表示できなくなります。")
        XCTAssertEqual(ja("Chapters: you can no longer jump from chapter to chapter."), "チャプター：チャプター単位で移動できなくなります。")
        XCTAssertEqual(ja("1 file needs your confirmation."), "確認が必要なファイルが1件あります。")
        XCTAssertEqual(String(format: ja("%lld files need your confirmation."), 6), "確認が必要なファイルが6件あります。")
        XCTAssertEqual(String(format: ja("Continue Without %@"), ja("timecode")), "タイムコードなしで続ける")
        XCTAssertEqual(ja("Continue Without Them"), "これらを省いて続ける")
        XCTAssertEqual(
            String(
                format: ja(
                    "If you continue, “%@” is replaced. The original moves to the Trash, and you can undo this."),
                "a.mov"),
            "続けると、“a.mov”は置き換えられます。元のファイルはゴミ箱に移動し、取り消すこともできます。")
        XCTAssertEqual(
            String(format: ja("If you continue, a new file is made and “%@” stays as it is."), "a.mov"),
            "続けると新しいファイルが作られ、“a.mov”はそのまま残ります。")
        XCTAssertEqual(
            String(format: ja("Open “%@” without %@?"), "a.mov", ja("timecode")), "“a.mov”をタイムコードなしで開きますか？")
        XCTAssertEqual(
            String(format: ja("Continued without %@. The new result is below."), ja("timecode")),
            "タイムコードを省いて続けました。新しい結果は下に表示されています。")
        XCTAssertEqual(
            String(
                format: ja(
                    "Couldn’t process “%@”: it contains %@, which MacEase can’t carry over. Nothing was changed."),
                "clip.mov", ja("timecode")),
            "“clip.mov”を処理できませんでした：タイムコードが含まれていますが、MacEaseでは引き継げません。ファイルは変更されていません。")
        XCTAssertEqual(String(format: ja("Left out, as you confirmed: %@."), ja("timecode")), "確認したとおり省きました：タイムコード。")
    }

    func testConsequencesMatchEveryOperationInBothLanguages() throws {
        let japanese = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
        let cases: [(OperationID, String, String, String, String)] = [
            (
                .videoRemoveAudio, "Extra audio: all audio tracks are removed.",
                "2本目以降のオーディオトラック：すべてのオーディオトラックが削除されます。",
                "Extra video: only the first video track is kept.", "2本目以降の映像トラック：最初の映像トラックだけが残ります。"
            ),
            (
                .videoExtractAudio, "Extra audio: only the first audio track is kept.",
                "2本目以降のオーディオトラック：最初のオーディオトラックだけが残ります。", "Extra video: the output contains no video tracks.",
                "2本目以降の映像トラック：出力に映像トラックは含まれません。"
            ),
            (
                .videoThumbnail, "Extra audio: the output contains no audio tracks.",
                "2本目以降のオーディオトラック：出力にオーディオトラックは含まれません。",
                "Extra video: only the first video track is used to create the output.",
                "2本目以降の映像トラック：最初の映像トラックだけを使って出力を作成します。"
            ),
            (
                .videoToGIF, "Extra audio: the output contains no audio tracks.",
                "2本目以降のオーディオトラック：出力にオーディオトラックは含まれません。",
                "Extra video: only the first video track is used to create the output.",
                "2本目以降の映像トラック：最初の映像トラックだけを使って出力を作成します。"
            ),
            (
                .videoToAPNG, "Extra audio: the output contains no audio tracks.",
                "2本目以降のオーディオトラック：出力にオーディオトラックは含まれません。",
                "Extra video: only the first video track is used to create the output.",
                "2本目以降の映像トラック：最初の映像トラックだけを使って出力を作成します。"
            ),
            (
                .videoToAnimatedWebP, "Extra audio: the output contains no audio tracks.",
                "2本目以降のオーディオトラック：出力にオーディオトラックは含まれません。",
                "Extra video: only the first video track is used to create the output.",
                "2本目以降の映像トラック：最初の映像トラックだけを使って出力を作成します。"
            ),
            (
                .videoSubtitles, "Extra audio: the output contains no audio tracks.",
                "2本目以降のオーディオトラック：出力にオーディオトラックは含まれません。",
                "Extra video: the output contains no video tracks.", "2本目以降の映像トラック：出力に映像トラックは含まれません。"
            ),
            (
                .audioSubtitles, "Extra audio: the output contains no audio tracks.",
                "2本目以降のオーディオトラック：出力にオーディオトラックは含まれません。",
                "Extra video: the output contains no video tracks.", "2本目以降の映像トラック：出力に映像トラックは含まれません。"
            ),
            (
                .videoEdit, "Extra audio: only the first audio track is kept.", "2本目以降のオーディオトラック：最初のオーディオトラックだけが残ります。",
                "Extra video: only the first video track is kept.", "2本目以降の映像トラック：最初の映像トラックだけが残ります。"
            ),
            (
                .audioConvert, "Extra audio: only the first audio track is kept.",
                "2本目以降のオーディオトラック：最初のオーディオトラックだけが残ります。",
                "Extra video: the output contains no video tracks.", "2本目以降の映像トラック：出力に映像トラックは含まれません。"
            ),
            (
                .audioCompress, "Extra audio: only the first audio track is kept.",
                "2本目以降のオーディオトラック：最初のオーディオトラックだけが残ります。",
                "Extra video: the output contains no video tracks.", "2本目以降の映像トラック：出力に映像トラックは含まれません。"
            ),
            (
                .audioNormalize, "Extra audio: only the first audio track is kept.",
                "2本目以降のオーディオトラック：最初のオーディオトラックだけが残ります。",
                "Extra video: the output contains no video tracks.", "2本目以降の映像トラック：出力に映像トラックは含まれません。"
            ),
            (
                .audioTrim, "Extra audio: only the first audio track is kept.", "2本目以降のオーディオトラック：最初のオーディオトラックだけが残ります。",
                "Extra video: the output contains no video tracks.", "2本目以降の映像トラック：出力に映像トラックは含まれません。"
            ),
            (
                .audioEnhance, "Extra audio: only the first audio track is used to create the output.",
                "2本目以降のオーディオトラック：最初のオーディオトラックだけを使って出力を作成します。", "Extra video: the output contains no video tracks.",
                "2本目以降の映像トラック：出力に映像トラックは含まれません。"
            ),
        ]
        let shared: [(UnpreservedStream, String, String)] = [
            (.subtitle, "Subtitles: they can no longer be turned on during playback.", "字幕：再生中に表示できなくなります。"),
            (
                .closedCaption, "Closed captions: they can no longer be turned on during playback.",
                "クローズドキャプション：再生中に表示できなくなります。"
            ),
            (
                .timecode,
                "Timecode: editing apps use it to line up clips. Leaving it out doesn’t affect picture or sound.",
                "タイムコード：編集アプリがクリップの位置合わせに使う情報です。省いても映像とオーディオには影響しません。"
            ),
            (.chapter, "Chapters: you can no longer jump from chapter to chapter.", "チャプター：チャプター単位で移動できなくなります。"),
            (
                .attachment, "Attachments: files stored inside, such as cover art or fonts, are left out.",
                "添付ファイル：カバー画像やフォントなど、ファイル内に保存されたものは含まれません。"
            ),
            (
                .metadata, "Timed metadata: details that change over time, such as location, are left out.",
                "時系列のメタデータ：位置情報など、時間とともに変わる情報は含まれません。"
            ),
            (
                .data, "Other data: things like markers or sensor readings are left out. Most players don’t use them.",
                "その他のデータ：マーカーやセンサーの記録などは含まれません。多くの再生アプリでは使われない情報です。"
            ),
        ]
        for (operation, audio, japaneseAudio, video, japaneseVideo) in cases {
            let expected: [(UnpreservedStream, String, String)] =
                shared + [
                    (.audio, audio, japaneseAudio), (.video, video, japaneseVideo),
                ]
            for (stream, english, translation) in expected {
                let message = UserMessages.consequence(of: stream, operation: operation)
                XCTAssertEqual(message, english, "\(operation): \(stream)")
                XCTAssertEqual(japanese.localizedString(forKey: message, value: nil, table: nil), translation)
            }
        }
    }

    func testEditorAsksBeforeOpeningAndSavesWithTheSameConsent() async throws {
        let directory = try workspace()
        let timecoded = try await timecodedClip(in: directory)
        let model = MediaEditorModel(
            urls: [timecoded], isVideo: true, settings: Engine.Settings(), staging: try staging(in: directory))
        addTeardownBlock { await model.close() }
        model.load()
        try await eventually { model.streamConsent != nil || model.failure != nil }
        XCTAssertNil(model.failure)
        XCTAssertFalse(model.ready)
        let request = try XCTUnwrap(model.streamConsent)
        XCTAssertEqual(request.purpose, .open)
        XCTAssertEqual(request.files.map(\.url), [timecoded])
        XCTAssertEqual(request.streams, [.timecode])
        XCTAssertEqual(request.title, "Open “timecoded.mov” without timecode?")
        XCTAssertEqual(request.actionTitle, "Open Without Timecode")

        model.continueWithoutStreams(request)
        try await eventually { model.canPlay || model.failure != nil }
        XCTAssertNil(model.failure)
        XCTAssertNil(model.streamConsent, "the same file is not asked about twice")
        XCTAssertNotNil(model.omittedStreamsNote)
        model.change { $0.photo.geometry.quarterTurns = 1 }
        let planned = try model.makeSave(replacingOriginal: false)
        XCTAssertEqual(planned.batch.items.map(\.omittedStreams), [[.timecode]])
        XCTAssertEqual(
            planned.batch.items.first?.requiredInputStamps?[timecoded],
            request.files.first?.omission.stamp.fileStamp)
        let engine = try JobEngine(supportDirectory: directory.appending(path: "engine"), concurrency: 1)
        let saved = await engine.run(planned.batch, settings: planned.settings) { _ in }
        guard case .succeeded(_, let warnings) = saved.outcomes.first else {
            return XCTFail("editor save failed: \(saved.outcomes)")
        }
        XCTAssertEqual(warnings, [.streamsOmitted([.timecode])])
        let original = try Data(contentsOf: timecoded)
        await model.saveFrame { batch, settings in
            Task { await engine.run(batch, settings: settings) { _ in } }
        }
        guard case .saved(let frame) = model.frameNote else {
            return XCTFail("consented single-video frame save failed: \(String(describing: model.frameNote))")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: frame.path))
        XCTAssertEqual(try Data(contentsOf: timecoded), original)
    }

    func testEditorAsksBeforeAddingAVideoThatLosesStreams() async throws {
        let directory = try workspace()
        let plain = directory.appending(path: "plain.mp4")
        try FileManager.default.copyItem(at: try fixture(), to: plain)
        let timecoded = try await timecodedClip(in: directory)
        let model = MediaEditorModel(
            urls: [plain], isVideo: true, settings: Engine.Settings(), staging: try staging(in: directory))
        addTeardownBlock { await model.close() }
        model.load()
        try await eventually { model.canPlay || model.failure != nil }
        XCTAssertNil(model.omittedStreamsNote)

        model.importVideos([timecoded])
        try await eventually { model.streamConsent != nil || model.failure != nil }
        let request = try XCTUnwrap(model.streamConsent)
        XCTAssertEqual(request.purpose, .add([timecoded]))
        XCTAssertEqual(model.values.sources.count, 1, "declining leaves the timeline unchanged")

        model.continueWithoutStreams(request)
        try await eventually { model.values.sources.count == 2 || model.failure != nil }
        XCTAssertNil(model.failure)
        try await eventually { model.canSave || model.failure != nil }
        XCTAssertNil(model.failure, "the joined preview keeps the consented omission")
        let original = try Data(contentsOf: timecoded)
        let engine = try JobEngine(supportDirectory: directory.appending(path: "engine"), concurrency: 1)
        let planned = try model.makeSave(replacingOriginal: false)
        let saved = await engine.run(planned.batch, settings: planned.settings) { _ in }
        guard case .succeeded(let outputs, _) = saved.outcomes.first else {
            return XCTFail("consented joined save failed: \(saved.outcomes)")
        }
        XCTAssertEqual(outputs.count, 1)
        model.seek(model.values.segments[0].outputDuration + 0.1)
        await model.saveFrame { batch, settings in
            Task { await engine.run(batch, settings: settings) { _ in } }
        }
        guard case .saved(let frame) = model.frameNote else {
            return XCTFail("consented frame save failed: \(String(describing: model.frameNote))")
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: frame.path))
        model.selectSegment(try XCTUnwrap(model.values.segments.last).id)
        model.toggleReverse()
        try await eventually { model.reverseProgress == nil }
        XCTAssertNil(model.reverseFailure)
        XCTAssertTrue(model.selectedSegment?.isReversed == true)
        XCTAssertEqual(try Data(contentsOf: timecoded), original)
    }

    func testAudioTrimAsksBeforeOpeningAndTrimsWithTheSameConsent() async throws {
        let directory = try workspace()
        let audio = try waveWithCuePoints(in: directory)
        let model = AudioTrimModel(url: audio, staging: try staging(in: directory), prefill: nil)
        addTeardownBlock { await model.close() }
        await model.load()
        XCTAssertNil(model.failure)
        XCTAssertFalse(model.ready)
        let request = try XCTUnwrap(model.streamConsent)
        XCTAssertEqual(request.files.map(\.url), [audio])
        XCTAssertEqual(request.operation, .audioTrim)
        XCTAssertEqual(request.streams, [.data])

        model.continueWithoutStreams(request)
        try await eventually { model.ready || model.failure != nil }
        XCTAssertNil(model.failure)
        XCTAssertEqual(model.omittedStreams, [.data])
        let trim = OperationRequest(
            op: .audioTrim, options: .audio(.trim(start: 0, end: model.duration / 2, fadeIn: 0, fadeOut: 0)),
            inputs: [audio], omittedStreams: model.omittedStreams)
        let engine = try JobEngine(supportDirectory: directory.appending(path: "engine"), concurrency: 1)
        let settings = Engine.Settings()
        let outcome = await engine.run(OperationPlanner.batch(for: trim, settings: settings), settings: settings) {
            _ in
        }
        guard case .succeeded(_, let warnings) = outcome.outcomes.first else {
            return XCTFail("trim failed: \(outcome.outcomes)")
        }
        XCTAssertEqual(warnings, [.streamsOmitted([.data])])
    }

    func testEditorAsksAgainWhenTheFileIsReplacedWhileAsking() async throws {
        let directory = try workspace()
        let timecoded = try await timecodedClip(in: directory)
        let model = MediaEditorModel(
            urls: [timecoded], isVideo: true, settings: Engine.Settings(), staging: try staging(in: directory))
        addTeardownBlock { await model.close() }
        model.load()
        try await eventually { model.streamConsent != nil || model.failure != nil }
        let shown = try XCTUnwrap(model.streamConsent)

        let replacement = try await timecodedClip(in: try workspace())
        try FileManager.default.removeItem(at: timecoded)
        try FileManager.default.copyItem(at: replacement, to: timecoded)
        model.continueWithoutStreams(shown)
        try await eventually { model.streamConsent != nil || model.canPlay || model.failure != nil }
        XCTAssertFalse(model.canPlay, "consent for the old file must not open the new one")
        let asked = try XCTUnwrap(model.streamConsent)
        XCTAssertNotEqual(asked.files.map(\.omission.stamp), shown.files.map(\.omission.stamp))

        model.continueWithoutStreams(asked)
        try await eventually { model.canPlay || model.failure != nil }
        XCTAssertNil(model.failure)
    }

    func testAudioTrimAsksAgainWhenTheFileIsReplacedWhileAsking() async throws {
        let directory = try workspace()
        let audio = try waveWithCuePoints(in: directory)
        let model = AudioTrimModel(url: audio, staging: try staging(in: directory), prefill: nil)
        addTeardownBlock { await model.close() }
        await model.load()
        let shown = try XCTUnwrap(model.streamConsent)

        let replacement = try Data(contentsOf: audio)
        try FileManager.default.removeItem(at: audio)
        try replacement.write(to: audio)
        model.continueWithoutStreams(shown)
        try await eventually { model.streamConsent != nil || model.ready || model.failure != nil }
        XCTAssertFalse(model.ready)
        XCTAssertTrue(model.omittedStreams.isEmpty)
        let asked = try XCTUnwrap(model.streamConsent)
        XCTAssertNotEqual(asked.files.map(\.omission.stamp), shown.files.map(\.omission.stamp))
    }

    func testAudioTrimRunRefusesAnOriginalReplacedAfterPreview() async throws {
        let directory = try workspace()
        let audio = try waveWithCuePoints(in: directory)
        let model = AudioTrimModel(url: audio, staging: try staging(in: directory), prefill: nil)
        addTeardownBlock { await model.close() }
        await model.load()
        model.continueWithoutStreams(try XCTUnwrap(model.streamConsent))
        try await eventually { model.ready || model.failure != nil }
        model.changeRange(start: 0, end: model.duration / 2)
        let trim = try model.trimRequest()
        XCTAssertEqual(trim.omittedStreams, [.data])

        var replacement = try Data(contentsOf: audio)
        replacement[44] ^= 0x7F
        try FileManager.default.removeItem(at: audio)
        try replacement.write(to: audio)
        var settings = Engine.Settings()
        settings.outputMode = .replace
        let engine = try JobEngine(supportDirectory: directory.appending(path: "engine"), concurrency: 1)
        let outcome = await engine.run(OperationPlanner.batch(for: trim, settings: settings), settings: settings) {
            _ in
        }
        XCTAssertEqual(outcome.outcomes, [.failed(.retryInputChanged)])
        let validReplacement = try AVAudioFile(forReading: audio)
        let samples = try XCTUnwrap(
            AVAudioPCMBuffer(pcmFormat: validReplacement.processingFormat, frameCapacity: 8_000))
        try validReplacement.read(into: samples)
        XCTAssertEqual(samples.frameLength, 8_000)
        let history = await engine.history.records
        XCTAssertTrue(history.isEmpty)
        XCTAssertNil(outcome.record)
        XCTAssertEqual(try Data(contentsOf: audio), replacement)
        XCTAssertEqual(try files(in: directory), ["cues.wav", "engine", "support"])
    }

    func testAudioEnhancementAsksFirstAndCarriesTheConsentIntoTheRun() async throws {
        let directory = try workspace()
        let source = directory.appending(path: "two-voices.ogg")
        let ffmpeg = Process()
        ffmpeg.executableURL = try XCTUnwrap(Bundle.main.resourceURL).appending(path: "media-tools/bin/ffmpeg")
        ffmpeg.arguments = [
            "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-f", "lavfi", "-i",
            "sine=frequency=660:duration=1", "-map", "0", "-map", "1", "-c:a", "libopus", source.path,
        ]
        try ffmpeg.run()
        ffmpeg.waitUntilExit()
        XCTAssertEqual(ffmpeg.terminationStatus, 0)
        var submitted: [Batch] = []
        let model = AudioEnhancementModel(source: source) { submitted.append($0) }

        model.enhance()
        try await eventually { model.streamConsent != nil || model.failure != nil }
        let declined = try XCTUnwrap(model.streamConsent)
        XCTAssertEqual(declined.purpose, .proceed)
        XCTAssertEqual(declined.operation, .audioEnhance)
        XCTAssertEqual(declined.streams, [.audio])
        model.streamConsent = nil
        XCTAssertTrue(submitted.isEmpty, "declining submits nothing")

        model.enhance()
        try await eventually { model.streamConsent != nil || model.failure != nil }
        model.continueWithoutStreams(try XCTUnwrap(model.streamConsent))
        XCTAssertEqual(submitted.map { $0.items.map(\.omittedStreams) }, [[[.audio]]])
        XCTAssertTrue(model.submitted)
    }

    private func runSpeed(_ inputs: [URL], jobs: JobCenter, settings: Engine.Settings) async throws -> BatchOutcome {
        let options = try XCTUnwrap(OperationPlanner.options(for: .videoSpeed, preset: "2", settings: settings))
        let outcome = await jobs.run(OperationRequest(op: .videoSpeed, options: options, inputs: inputs)).value
        return try XCTUnwrap(outcome)
    }

    private func continueAndWait(_ id: UUID, jobs: JobCenter) async throws -> ActivitySession {
        let finished = jobs.showsFinished
        defer { jobs.showsFinished = finished }
        var child: ActivitySession?
        jobs.showsFinished = { [weak jobs] batch, outcome in
            child = jobs?.sessions[outcome.batchID]
            return finished?(batch, outcome) ?? false
        }
        jobs.continueWithoutStreams(id)
        try await eventually { child != nil }
        return try XCTUnwrap(child)
    }

    private func files(in directory: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: directory.path).filter { !$0.hasPrefix(".") }.sorted()
    }

    private func makePanels(jobs: JobCenter, store: SettingsStore, in directory: URL) -> PanelCoordinator {
        let organization = OrganizationController(jobs: jobs, store: store, supportDirectory: directory)
        let panels = PanelCoordinator(jobs: jobs, store: store, organization: organization)
        jobs.askAgain = { [weak panels] in panels?.askAgain($0, files: $1, reason: $2) ?? false }
        addTeardownBlock { await panels.closeFeatureWindows() }
        return panels
    }

    private func visiblePanel<Content: View>(_: Content.Type) -> Content? {
        NSApp.windows.filter(\.isVisible).compactMap {
            ($0.contentViewController as? NSHostingController<Content>)?.rootView
        }.first
    }

    private func makeActivity(
        in directory: URL,
        deliver: ((UNNotificationRequest, @escaping @Sendable (Error?) -> Void) -> Void)? = nil
    ) throws -> (JobCenter, ActivityWindow, SettingsStore) {
        let defaults = try makeIsolatedDefaults()
        let store = SettingsStore(defaults: defaults)
        store.notificationsEnabled = deliver != nil
        let engine = try JobEngine(supportDirectory: directory.appending(path: "engine"), concurrency: 1)
        let notifier = deliver.map { BatchNotifier(settings: store, deliver: $0) } ?? BatchNotifier(settings: store)
        let jobs = JobCenter(engine: engine, settings: store, notifier: notifier)
        let activity = ActivityWindow(jobs: jobs, notifier: notifier)
        return (jobs, activity, store)
    }

    private func brokenMovie(in directory: URL) throws -> URL {
        let broken = directory.appending(path: "broken.mov")
        try (Data([0, 0, 0, 0x14]) + Data("ftypqt  ".utf8) + Data(repeating: 0, count: 2_048)).write(to: broken)
        return broken
    }

    private func fixture() throws -> URL {
        try XCTUnwrap(Bundle(for: Self.self).url(forResource: "ffmpeg-h264-aac", withExtension: "mp4"))
    }

    private func staging(in directory: URL) throws -> StagingArea {
        let support = directory.appending(path: "support")
        try FileManager.default.createDirectory(at: support, withIntermediateDirectories: false)
        return StagingArea(supportDirectory: support)
    }

    private func workspace() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appending(path: "MacEaseAppTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: directory) }
        return directory
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out waiting for the consent flow")
    }

    /// A trim cannot keep cue chunks.
    private func waveWithCuePoints(in directory: URL) throws -> URL {
        let sampleRate: UInt32 = 8_000
        let samples = (0..<Int(sampleRate)).map { Int16(sin(Double($0) / 4) * 8_000) }
        func little<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var format = little(UInt16(1)) + little(UInt16(1)) + little(sampleRate) + little(sampleRate * 2)
        format += little(UInt16(2)) + little(UInt16(16))
        let audio = samples.reduce(into: Data()) { $0 += little($1) }
        let cue =
            little(UInt32(1)) + Data(repeating: 0, count: 8)
            + Data("data".utf8) + Data(repeating: 0, count: 12)
        let chunks = [("fmt ", format), ("data", audio), ("cue ", cue)]
            .reduce(into: Data()) { $0 += Data($1.0.utf8) + little(UInt32($1.1.count)) + $1.1 }
        let url = directory.appending(path: "cues.wav")
        try (Data("RIFF".utf8) + little(UInt32(4 + chunks.count)) + Data("WAVE".utf8) + chunks).write(to: url)
        return url
    }

    private func timecodedClip(in directory: URL) async throws -> URL {
        let asset = AVURLAsset(url: try fixture())
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        let videoTrack = try XCTUnwrap(videoTracks.first)
        let duration = try await asset.load(.duration)
        let destination = directory.appending(path: "timecoded.mov")
        let writer = try AVAssetWriter(outputURL: destination, fileType: .mov)
        let reader = try AVAssetReader(asset: asset)
        let videoOut = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: nil)
        reader.add(videoOut)
        let videoIn = AVAssetWriterInput(
            mediaType: .video, outputSettings: nil,
            sourceFormatHint: try await videoTrack.load(.formatDescriptions).first)
        var format: CMTimeCodeFormatDescription?
        XCTAssertEqual(
            CMTimeCodeFormatDescriptionCreate(
                allocator: kCFAllocatorDefault, timeCodeFormatType: kCMTimeCodeFormatType_TimeCode32,
                frameDuration: CMTime(value: 1, timescale: 24), frameQuanta: 24, flags: 0, extensions: nil,
                formatDescriptionOut: &format), noErr)
        let timecodeFormat = try XCTUnwrap(format)
        let timecodeIn = AVAssetWriterInput(mediaType: .timecode, outputSettings: nil, sourceFormatHint: timecodeFormat)
        writer.add(videoIn)
        writer.add(timecodeIn)
        XCTAssertTrue(reader.startReading())
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var frameNumber = Int32(0).bigEndian
        var block: CMBlockBuffer?
        XCTAssertEqual(
            CMBlockBufferCreateWithMemoryBlock(
                allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: MemoryLayout<Int32>.size,
                blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                dataLength: MemoryLayout<Int32>.size, flags: 0, blockBufferOut: &block), noErr)
        let buffer = try XCTUnwrap(block)
        XCTAssertEqual(
            CMBlockBufferReplaceDataBytes(
                with: &frameNumber, blockBuffer: buffer, offsetIntoDestination: 0,
                dataLength: MemoryLayout<Int32>.size), noErr)
        var timing = CMSampleTimingInfo(duration: duration, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var size = MemoryLayout<Int32>.size
        var sample: CMSampleBuffer?
        XCTAssertEqual(
            CMSampleBufferCreate(
                allocator: kCFAllocatorDefault, dataBuffer: buffer, dataReady: true, makeDataReadyCallback: nil,
                refcon: nil, formatDescription: timecodeFormat, sampleCount: 1, sampleTimingEntryCount: 1,
                sampleTimingArray: &timing, sampleSizeEntryCount: 1, sampleSizeArray: &size,
                sampleBufferOut: &sample), noErr)
        while !timecodeIn.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) }
        XCTAssertTrue(timecodeIn.append(try XCTUnwrap(sample)))
        timecodeIn.markAsFinished()
        while true {
            guard videoIn.isReadyForMoreMediaData else {
                try await Task.sleep(for: .milliseconds(1))
                continue
            }
            guard let videoSample = videoOut.copyNextSampleBuffer() else {
                videoIn.markAsFinished()
                break
            }
            XCTAssertTrue(videoIn.append(videoSample))
        }
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return destination
    }
}
