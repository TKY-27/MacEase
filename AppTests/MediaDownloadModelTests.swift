import SwiftUI
import Vision
import XCTest

@testable import Engine
@testable import MacEase

@MainActor
final class MediaDownloadModelTests: XCTestCase {
    func testDownloadRequestErrorsUseTheTranslatedReasonWithoutAnEmptyFilename() throws {
        let japanese = try XCTUnwrap(Bundle.main.path(forResource: "ja", ofType: "lproj").flatMap(Bundle.init(path:)))
        let reasons = [
            "Image galleries keep their original formats": "ギャラリーの画像は元の形式で保存されます",
            "Subtitle language is unavailable": "選択した言語の字幕は利用できません",
            "Gallery route lookup failed": "ギャラリーの取得方法を確認できませんでした",
            "The audio track headers are incomplete": "オーディオトラックのヘッダに欠落があります",
            "The remuxed media is incomplete": "トラックをまとめ直したファイルに欠落があります",
        ]
        for (key, translation) in reasons {
            XCTAssertEqual(japanese.localizedString(forKey: key, value: nil, table: nil), translation)
        }
        let reason = "Subtitle language is unavailable"
        XCTAssertEqual(
            UserMessages.describeDownloadRequestError(EngineError.invalidInput(.malformed(reason))),
            String(localized: "Subtitle language is unavailable"))
    }

    func testMultipleLinkSeparatorsPreservePathsAndRedirectQueries() throws {
        let known = try XCTUnwrap(URL(string: "https://example.com/old"))
        let intake = MediaLinkIntake(
            "HTTPS://EXAMPLE.COM/old https://EXAMPLE.com/a,b?q=1,2&next=https://other.test/x%20y%2Cz"
                + ",HTTP://Example.COM/b\tbad\nhttps://example.com/c\r\nhttp://example.com/b",
            existing: [known])
        XCTAssertEqual(
            intake.additions.map(\.url.absoluteString),
            [
                "https://example.com/a,b?q=1,2&next=https://other.test/x%20y%2Cz",
                "http://example.com/b", "https://example.com/c",
            ])
        XCTAssertEqual(intake.invalid, [4])
        XCTAssertEqual(intake.additions.map(\.number), [2, 3, 5])
        XCTAssertFalse(intake.exceedsLimit)
    }

    func testDistinctLinkLimitIncludesAlreadyQueuedPages() throws {
        let pages = (0..<101).map { "https://example.com/\($0)" }
        let queued = try XCTUnwrap(URL(string: pages[0]))
        let repeated = Array(repeating: pages[1], count: 105)
        let within = MediaLinkIntake((repeated + pages.prefix(100)).joined(separator: " "), existing: [queued])
        XCTAssertFalse(within.exceedsLimit)
        XCTAssertEqual(within.additions.map(\.url.absoluteString), Array(pages[1..<100]))
        let over = MediaLinkIntake(pages.dropFirst().joined(separator: "\t"), existing: [queued])
        XCTAssertTrue(over.exceedsLimit)
    }

    func testFailedLinkCanBeAddedAgainAndStillCountsTowardTheLimit() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        let script = """
            #!/bin/sh
            for page; do :; done
            if [ "$page" = "https://example.com/again" ] && [ ! -e '\(root.path)/ready' ]; then exit 1; fi
            name=$(basename "$page")
            printf '{"id":"%s","title":"%s","webpage_url":"%s"}' "$name" "$name" "$page"
            """
        try Data(script.utf8).write(to: tools.python)
        let failed = try XCTUnwrap(URL(string: "https://example.com/again"))
        model.editURLs("https://example.com/kept \(failed)")
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.failures.map(\.url), [failed])
        XCTAssertTrue(model.urls.isEmpty)
        model.editURLs((1...99).map { "https://example.com/\($0)" }.joined(separator: " "))
        XCTAssertNotNil(model.error)
        XCTAssertTrue(model.pending.isEmpty)
        XCTAssertEqual(model.failures.map(\.url), [failed])
        try Data().write(to: root.appending(path: "ready"))
        model.urls = "\(failed) \(failed) https://example.com/kept"
        model.analyze()
        XCTAssertEqual(model.pending, [failed])
        XCTAssertTrue(model.failures.isEmpty)
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.sources.map(\.title), ["kept", "again"])
        XCTAssertTrue(model.failures.isEmpty)
    }

    func testEmptyPlaylistStaysRetryableButDuplicateResultsDoNot() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        let script = """
            #!/bin/sh
            for page; do :; done
            if [ "$page" = https://example.com/empty ]; then
                if [ ! -f '\(root.path)/ready' ]; then echo '{"entries":[]}'; exit 0; fi
                echo '{"id":"new","title":"New","webpage_url":"https://example.com/new"}'
            else
                echo '{"id":"same","title":"Same","webpage_url":"https://example.com/same"}'
            fi
            """
        try Data(script.utf8).write(to: tools.python)
        model.editURLs("https://example.com/one https://example.com/empty https://example.com/two")
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.sources.map(\.title), ["Same"])
        XCTAssertEqual(model.failures.map(\.url.absoluteString), ["https://example.com/empty"])
        XCTAssertTrue(model.canRetryAnalysis)
        try Data().write(to: root.appending(path: "ready"))
        model.retryAnalysis()
        try await eventually { !model.isAnalyzing }
        XCTAssertTrue(model.failures.isEmpty)
        XCTAssertEqual(Set(model.sources.map(\.title)), ["New", "Same"])
    }

    func testFailedLinksRetrySeparatelyOrTogetherWithoutLosingDraftOrEdits() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        let script = """
            #!/bin/sh
            for page; do :; done
            name=${page##*/}
            if [ "$name" != kept ] && [ ! -e '\(root.path)/ready' ]; then exit 1; fi
            printf '{"id":"%s","title":"%s","webpage_url":"%s","duration":10}' "$name" "$name" "$page"
            """
        try Data(script.utf8).write(to: tools.python)
        let pages = try ["first?token=secret", "kept", "second", "third"].map {
            try XCTUnwrap(URL(string: "https://example.com/" + $0))
        }
        model.editURLs(pages.map(\.absoluteString).joined(separator: " "))
        try await eventually { !model.isAnalyzing }
        let kept = try XCTUnwrap(model.sources.first)
        model.setVideoRanges([1..<4], for: kept)
        model.editName(kept)
        model.nameDraft = "Edited"
        model.commitName()
        XCTAssertTrue(model.canRetryAnalysis)
        let labels = model.failures.map { model.failureLabel($0) }
        XCTAssertEqual(Set(labels).count, 3)
        XCTAssertTrue(labels.allSatisfy { $0.contains("example.com") && !$0.contains("secret") })
        try Data().write(to: root.appending(path: "ready"))
        model.urls = "https://example.com/draft"
        XCTAssertFalse(model.canRetryAnalysis)
        model.retryAnalysis(pages[2])
        model.retryAnalysis(pages[2])
        XCTAssertEqual(model.pending, [pages[2]])
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.urls, "https://example.com/draft")
        XCTAssertEqual(model.sources.map(\.webpageURL), [pages[1], pages[2]])
        model.urls = ""
        model.retryAnalysis()
        XCTAssertEqual(model.pending, [pages[0], pages[3]])
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.sources.map(\.webpageURL), pages)
        XCTAssertTrue(model.failures.isEmpty)
        XCTAssertFalse(model.canRetryAnalysis)
        XCTAssertEqual(model.videoRanges[kept.id], [1..<4])
        XCTAssertEqual(model.customNames[kept.id], "Edited")
    }

    func testFailuresKeepInputNumbersAcrossCompletionRemovalAndRetry() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        let release = root.appending(path: "release")
        let script = """
            #!/bin/sh
            for page; do :; done
            case "$page" in
              */kept) echo '{"id":"kept","title":"Kept","webpage_url":"https://example.com/kept"}'; exit 0;;
              */slow) while [ ! -e '\(release.path)' ]; do sleep 0.05; done;;
            esac
            exit 1
            """
        try Data(script.utf8).write(to: tools.python)
        model.editURLs(
            "https://example.com/kept invalid https://example.com/slow https://example.com/kept https://example.com/fast"
        )
        XCTAssertTrue(try XCTUnwrap(model.error).contains("2"))
        try await eventually { model.failures.first?.url.lastPathComponent == "fast" }
        try Data().write(to: release)
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.failures.map(\.url.lastPathComponent), ["slow", "fast"])
        XCTAssertEqual(model.failures.map { model.failureLabel($0) }, ["#3  example.com", "#5  example.com"])
        let kept = try XCTUnwrap(model.sources.first)
        model.removeSources([kept.id])
        model.retryAnalysis(model.failures.first?.url)
        model.addDroppedLinks(["https://example.com/last"])
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.failures.map(\.url.lastPathComponent), ["slow", "fast", "last"])
        XCTAssertEqual(
            model.failures.map { model.failureLabel($0) }, ["#3  example.com", "#5  example.com", "#6  example.com"])
        let removed = model.failures[1].url
        model.removeFailure(removed)
        model.retryAnalysis()
        XCTAssertEqual(model.pending.map(\.lastPathComponent), ["slow", "last"])
        try await eventually { !model.isAnalyzing }
        model.images = true
        XCTAssertFalse(model.urls.contains(removed.absoluteString))
        XCTAssertTrue(model.urls.contains("https://example.com/last"))
    }

    func testSwitchingToImagesRestoresOnlyRemainingPagesInInputOrderBeforeDraft() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        let script = """
            #!/bin/sh
            for page; do :; done
            name=${page##*/}
            if [ "$name" = failed ]; then exit 1; fi
            printf '{"id":"%s","title":"%s","webpage_url":"%s"}' "$name" "$name" "$page"
            """
        try Data(script.utf8).write(to: tools.python)
        let links = ["removed", "failed", "downloaded", "kept", "pending", "draft"].map { "https://example.com/" + $0 }
        model.editURLs(links.prefix(4).joined(separator: " "))
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.sources.map(\.title), ["removed", "downloaded", "kept"])
        XCTAssertEqual(model.failures.map(\.url.absoluteString), [links[1]])
        model.removeSources([try XCTUnwrap(model.sources.first).id])
        model.selectedIDs = [try XCTUnwrap(model.sources.first).id]
        model.download { _ in (UUID(), Task { nil }) }
        model.addDroppedLinks([links[4]])
        model.urls = links[5]
        model.kind = .audio
        XCTAssertEqual(model.sources.map(\.title), ["kept"])
        XCTAssertEqual(model.urls, links[5])
        model.kind = .images
        XCTAssertEqual(model.urls, [links[1], links[3], links[4], links[5]].joined(separator: "\n"))
        XCTAssertTrue(model.sources.isEmpty && model.failures.isEmpty && model.pending.isEmpty)
        XCTAssertEqual(model.downloads.map(\.selection.source.title), ["downloaded"])
    }

    private func thumbnailFixture(in root: URL) async throws -> (MediaDownloadModel, [URL], URL) {
        let tools = try fakeTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        let entries = (0..<68).map { index in
            [
                "id": String(index), "title": "Video",
                "webpage_url": "https://example.com/\(index)", "thumbnail": "https://cdn.example.com/\(index)",
            ]
        }
        let listing = try JSONSerialization.data(withJSONObject: ["entries": entries])
        try listing.write(to: root.appending(path: "listing"))
        let image = try XCTUnwrap(
            CGContext(
                data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?
                .makeImage())
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        try png.write(to: root.appending(path: "image"))
        let packet = withUnsafeBytes(of: UInt32(png.count).bigEndian) { Data($0) } + png
        try packet.write(to: root.appending(path: "packet"))
        let log = root.appending(path: "fetches")
        let script = """
            #!/bin/sh
            case "$5" in
            https://cdn.example.com/*)
                shift 4
                echo "$*" >> '\(log.path)'
                if [ "$#" -eq 1 ]; then cat '\(root.path)/image'; exit; fi
                if [ "$1" = https://cdn.example.com/0 ] && [ -f '\(root.path)/stall' ]; then
                    echo $$ > '\(root.path)/pid'
                    for index in 3 2 1; do
                        printf "\\00$index"
                        cat '\(root.path)/packet'
                    done
                    exec sleep 45
                fi
                index=0
                for thumb; do
                    printf "\\00$index"
                    cat '\(root.path)/packet'
                    index=$((index + 1))
                done ;;
            *) cat '\(root.path)/listing' ;;
            esac
            """
        try Data(script.utf8).write(to: tools.python)
        model.urls = "https://example.com/list"
        model.analyze()
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.sources.count, 68)
        guard model.sources.count == 68 else { throw CocoaError(.fileReadCorruptFile) }
        let links = try model.sources.map { try XCTUnwrap($0.thumbnailURL) }
        return (model, links, log)
    }

    func testThumbnailsFillFreeSlotsAndCancelOnlyRemainingHiddenWork() async throws {
        let root = try fixtureFolder()
        let (model, links, log) = try await thumbnailFixture(in: root)
        try Data().write(to: root.appending(path: "stall"))
        for source in model.sources.prefix(8) { model.showThumbnail(source) }
        try await eventually { model.thumbnails.count == 7 }
        XCTAssertEqual(Set(model.thumbnails.keys), Set(links[1...7]))
        let requests = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(requests.first?.split(separator: " ").count, 4)
        XCTAssertTrue(requests.dropFirst().allSatisfy { $0.split(separator: " ").count <= 3 })
        let text = try String(contentsOf: root.appending(path: "pid"), encoding: .utf8)
        let pid = try XCTUnwrap(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        XCTAssertEqual(kill(pid, 0), 0)
        model.hideThumbnail(model.sources[0].id)
        try await eventually { kill(pid, 0) == -1 && errno == ESRCH }
        XCTAssertEqual(model.thumbnails.count, 7)
    }

    func testOnlyVisibleThumbnailsLoadInBatchesAndCacheStaysBounded() async throws {
        let (model, links, log) = try await thumbnailFixture(in: fixtureFolder())
        model.showThumbnail(model.sources[0])
        model.hideThumbnail(model.sources[0].id)
        for source in model.sources.suffix(4) { model.showThumbnail(source) }
        try await eventually { model.thumbnails.count == 4 }
        XCTAssertEqual(Set(model.thumbnails.keys), Set(links.suffix(4)))
        XCTAssertEqual(try XCTUnwrap(model.thumbnails[links[64]]).width, 2)
        for source in model.sources.suffix(3) { model.hideThumbnail(source.id) }
        for start in stride(from: 0, to: 64, by: 4) {
            let visible = model.sources[start..<(start + 4)]
            for source in visible { model.showThumbnail(source) }
            try await eventually { links[start..<(start + 4)].allSatisfy { model.thumbnails[$0]?.width == 2 } }
            _ = try XCTUnwrap(model.thumbnails[links[start]])
            for source in visible { model.hideThumbnail(source.id) }
        }
        XCTAssertEqual(model.thumbnails.count, 64)
        XCTAssertNotNil(model.thumbnails[links[64]])
        XCTAssertNil(model.thumbnails[links[65]])
        let requests = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        XCTAssertEqual(requests.count, 17)
        XCTAssertTrue(requests.allSatisfy { $0.split(separator: " ").count == 4 })
        model.clearResults()
        XCTAssertTrue(model.thumbnails.isEmpty)
    }

    func testResolutionWidthsAndSubtitleChoicesTrackSelectionAndTrimChanges() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        let script = """
            #!/bin/sh
            for page; do :; done
            name=${page##*/}
            if [ "$name" = first ]; then width=1280; lang=ja; else width=960; lang=en; fi
            printf '{"id":"%s","title":"%s","webpage_url":"%s","duration":10,"formats":[{"height":720,"width":%s,"ext":"mp4"}],"subtitles":{"%s":[{"ext":"vtt"}]}}' "$name" "$name" "$page" "$width" "$lang"
            """
        try Data(script.utf8).write(to: tools.python)
        model.editURLs("https://example.com/first https://example.com/second")
        try await eventually { !model.isAnalyzing }
        let first = try XCTUnwrap(model.sources.first)
        XCTAssertEqual(model.resolutions, [720])
        XCTAssertEqual(model.resolutionTitle(720), "720p")
        XCTAssertTrue(model.subtitles.isEmpty)
        model.setVideoRanges([1..<4], for: first)
        XCTAssertEqual(model.trimmedCount, 1)
        XCTAssertEqual(model.subtitles.map(\.language), ["en"])
        model.kind = .audio
        XCTAssertEqual(model.trimmedCount, 0)
        XCTAssertTrue(model.subtitles.isEmpty)
        model.kind = .video
        model.setVideoRanges([], for: first)
        XCTAssertEqual(model.trimmedCount, 0)
        XCTAssertTrue(model.subtitles.isEmpty)
        model.selectedIDs = [first.id]
        XCTAssertEqual(model.resolutionTitle(720), "1280 × 720")
        XCTAssertEqual(model.subtitles.map(\.language), ["ja"])
        model.selectedIDs = []
        XCTAssertEqual(model.resolutionTitle(720), "720p")
        model.removeSources([first.id])
        XCTAssertEqual(model.resolutionTitle(720), "960 × 720")
        XCTAssertEqual(model.subtitles.map(\.language), ["en"])
    }

    func testMixedClipboardAndDropKeepValidLinksInOrderAcrossModes() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let script = """
            #!/bin/sh
            for argument; do page="$argument"; done
            case "$*" in
              *--dump-json*) printf '[[2,{"title":"Gallery"}],[3,"http://cdn.invalid/i.jpg",{"extension":"jpg"}]]';;
              *"from gallery_dl import extractor"*) printf '["directlink:"]';;
              *) printf '{"id":"video","title":"Video","webpage_url":"%s"}' "$page";;
            esac
            """
        try Data(script.utf8).write(to: tools.python)
        let pasteboard = NSPasteboard(name: .init("MediaLinks-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        let pages = try ["a", "b", "c", "d", "e"].map { try XCTUnwrap(URL(string: "https://example.com/" + $0)) }
        pasteboard.clearContents()
        pasteboard.setString(
            "\(pages[0]) \(pages[1])\thttps://user:secret@example.com/?private=123\n\(pages[2]),\(pages[3])",
            forType: .string)
        for kind in [MediaDownloadKind.video, .audio, .images] {
            let model = MediaDownloadModel(destination: root, tools: tools)
            addTeardownBlock { await model.close() }
            model.kind = kind
            if kind == .video {
                model.editURLs(try XCTUnwrap(pasteboard.string(forType: .string)))
            } else {
                model.pasteClipboardURLs(pasteboard.name)
            }
            XCTAssertEqual(model.pending, Array(pages.prefix(4)))
            XCTAssertEqual(model.waitingCount, 2)
            let warning = try XCTUnwrap(model.error)
            XCTAssertTrue(warning.contains("3"))
            XCTAssertFalse(warning.contains("secret") || warning.contains("private"))
            try await eventually { !model.isAnalyzing }
            XCTAssertEqual(model.sources.map(\.webpageURL), Array(pages.prefix(4)))
            XCTAssertEqual(model.error, warning)
            model.addDroppedLinks(["\(pages[0])\t\(pages[4]),\(pages[4])"])
            XCTAssertEqual(model.pending, [pages[4]])
            try await eventually { !model.isAnalyzing }
            XCTAssertEqual(model.sources.map(\.webpageURL), pages)
            XCTAssertEqual(model.selectedIDs.count, kind == .images ? 0 : 5)
            if kind == .images {
                model.kind = .video
                XCTAssertEqual(model.urls, pages.map(\.absoluteString).joined(separator: "\n"))
            }
        }
    }

    func testNameDraftCommitsOnReturnFocusChangeAndDownloadButCancelsOnEscape() async throws {
        let root = try fixtureFolder()
        let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root, count: 2))
        addTeardownBlock { await model.close() }
        model.urls = "https://example.com/list"
        model.analyze()
        try await eventually { model.sources.count == 2 }
        let first = model.sources[0]
        let second = model.sources[1]
        model.selectedIDs = [first.id]
        model.editName(first)
        model.nameDraft = " ..旅行の記録. "
        model.submitURLs { _ in
            XCTFail("Return started a download"); throw CancellationError()
        }
        XCTAssertNil(model.editingID)
        XCTAssertEqual(model.customNames[first.id], "旅行の記録")
        XCTAssertEqual(model.selectedIDs, [first.id])
        model.editName(first)
        model.nameDraft = "Discard"
        model.cancelName()
        XCTAssertEqual(model.customNames[first.id], "旅行の記録")
        model.selectedIDs.removeAll()
        model.kind = .audio
        model.selectedIDs = [first.id]
        model.editName(first)
        XCTAssertEqual(model.nameDraft, "旅行の記録")
        model.nameDraft = " ... "
        model.editName(second)
        XCTAssertNil(model.customNames[first.id])
        model.nameDraft = "Remaining"
        model.editName(first)
        XCTAssertEqual(model.customNames[second.id], "Remaining")
        model.nameDraft = "Downloaded"
        model.download { request in
            XCTAssertEqual(request.selections.map(\.customName), ["Downloaded"])
            XCTAssertTrue(request.selections.allSatisfy { $0.format.audioOnly })
            return (UUID(), Task { nil })
        }
        XCTAssertNil(model.editingID)
        XCTAssertEqual(model.customNames, [second.id: "Remaining"])
        model.clearResults()
        XCTAssertTrue(model.customNames.isEmpty)
    }

    func testTrimsOnlyOverrideTheEditedVideo() async throws {
        let model = try await selectedDownloads(in: fixtureFolder(), count: 2)
        let first = model.sources[0]
        let ranges = [0.5..<2, 5..<8.5]
        let captions = try XCTUnwrap(first.subtitles.first)
        model.format = .mkv
        model.subtitle = captions
        model.selectedIDs.remove(first.id)
        model.setVideoRanges(ranges, for: first)
        model.kind = .audio
        model.download { request in
            XCTAssertTrue(request.selections.allSatisfy { $0.videoRanges.isEmpty && $0.format == .audio })
            throw CancellationError()
        }
        model.kind = .video
        model.editName(first)
        model.nameDraft = "Highlights"
        model.download { request in
            XCTAssertEqual(request.selections.map(\.videoRanges), [ranges, []])
            XCTAssertEqual(request.selections.map(\.format), [.mp4, .mkv])
            XCTAssertEqual(request.selections.map(\.subtitle), [nil, captions])
            XCTAssertEqual(request.selections.map(\.customName), ["Highlights", nil])
            return (UUID(), Task { nil })
        }
        XCTAssertTrue(model.videoRanges.isEmpty)
    }

    func testTrimSheetSplitsAndDeletesBeforeDownload() async throws {
        let model = try await selectedDownloads(in: fixtureFolder(), count: 1)
        let source = try XCTUnwrap(model.sources.first)
        let host = NSHostingView(
            rootView: DownloadTrimSheet(source: source, ranges: []) { model.setVideoRanges($0, for: source) }
                .background(Color(nsColor: .windowBackgroundColor)))
        let window = hostedWindow(host, frame: NSRect(origin: .zero, size: host.fittingSize))
        window.level = .belowDesktop
        window.orderFront(nil)
        defer { window.close() }
        try await PreviewFixtures.withAccessibilityEnabled {
            for title in [String(localized: "Split"), String(localized: "Delete Segment"), String(localized: "Apply")] {
                try await HostedControl.press(title, in: host)
                if title == String(localized: "Split") {
                    host.layoutSubtreeIfNeeded()
                    let rendered = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                    host.cacheDisplay(in: host.bounds, to: rendered)
                    let snapshot = XCTAttachment(
                        data: try XCTUnwrap(rendered.representation(using: .png, properties: [:])),
                        uniformTypeIdentifier: "public.png")
                    snapshot.name = "trim-panel"
                    snapshot.lifetime = .keepAlways
                    add(snapshot)
                }
            }
        }
        XCTAssertEqual(model.videoRanges[source.id], [0..<5])
        XCTAssertTrue(model.downloads.isEmpty)
    }

    func testReopeningDownloadForSameFolderRefocusesLinksAndKeepsPendingRows() async throws {
        let root = try fixtureFolder()
        let support = root.appending(path: "support")
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        let jobs = JobCenter(
            engine: try JobEngine(supportDirectory: support, concurrency: 1),
            settings: settings, notifier: BatchNotifier(settings: settings))
        let organization = OrganizationController(jobs: jobs, store: settings, supportDirectory: support)
        let panels = PanelCoordinator(jobs: jobs, store: settings, organization: organization)
        addTeardownBlock { await panels.closeFeatureWindows() }
        let existing = Set(HostConfiguration.registeredCompanionWindows())
        let model = panels.showMediaDownload(root, tools: try fakeTools(in: root))
        let window = try XCTUnwrap(HostConfiguration.registeredCompanionWindows().first { !existing.contains($0) })
        window.makeKeyAndOrderFront(nil)
        try await eventually { window.firstResponder is NSTextView }
        model.urls = "https://example.com/video"
        model.analyze()
        try await eventually { model.canDownload }
        let source = try XCTUnwrap(model.sources.first)
        model.urls = "https://example.com/draft"
        model.editName(source)
        try await eventually { (window.firstResponder as? NSTextView)?.string == source.title }
        XCTAssertTrue(panels.showMediaDownload(root) === model)
        try await eventually { (window.firstResponder as? NSTextView)?.string == "https://example.com/draft" }
        XCTAssertEqual(model.sources.map(\.id), [source.id])
        XCTAssertEqual(jobs.downloadRenames.count, 1)
        XCTAssertFalse(panels.showMediaDownload(support) === model)
        XCTAssertEqual(model.destination, root)
        window.close()
        XCTAssertFalse(panels.showMediaDownload(root) === model)
    }

    func testHostedURLFieldAppendsWithReturnAndDownloadsOnlyWhenEmpty() async throws {
        let root = try fixtureFolder()
        let tools = try distinctTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        var requested: [String] = []
        let host = NSHostingView(
            rootView: MediaDownloadView(
                model: model, close: {},
                start: { request in
                    requested += request.selections.map(\.source.title)
                    return (UUID(), Task { nil })
                }, progress: { _ in nil }))
        let window = hostedWindow(host, frame: NSRect(x: 0, y: 0, width: 820, height: 640))
        window.level = .belowDesktop
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        func send(_ key: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                    windowNumber: window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        for (index, name) in ["first", "second"].enumerated() {
            try await eventually { window.firstResponder is NSTextView }
            let editor = try XCTUnwrap(window.firstResponder as? NSTextView)
            XCTAssertEqual(editor.string, "")
            editor.insertText("https://example.com/" + name, replacementRange: editor.selectedRange())
            try await eventually { model.hasDraft }
            try send("\r", 36)
            try await eventually { !model.isAnalyzing && model.sources.count == index + 1 }
            XCTAssertTrue(requested.isEmpty)
        }
        try send("\u{F701}", 125, [.function, .numericPad])
        try await eventually { !(window.firstResponder is NSTextView) }
        try send(" ", 49)
        try await eventually { model.selectedSources.map(\.title) == ["second"] }
        try send("\u{7f}", 51)
        try await eventually { model.sources.map(\.title) == ["second"] }
        try send("l", 37, .command)
        try await eventually { window.firstResponder is NSTextView }
        try send("\r", 36)
        try await eventually { requested == ["second"] }
        XCTAssertTrue(model.sources.isEmpty)
    }

    func testHostedNameEditorHandlesReturnEscapeAndDownload() async throws {
        let root = try fixtureFolder()
        let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root))
        addTeardownBlock { await model.close() }
        model.urls = "https://example.com/video"
        model.analyze()
        try await eventually { model.canDownload }
        let source = try XCTUnwrap(model.sources.first)
        var requests: [MediaDownloadRequest] = []
        var closed = false
        let host = NSHostingView(
            rootView: MediaDownloadView(
                model: model, close: { closed = true },
                start: { request in
                    requests.append(request)
                    return (UUID(), Task { nil })
                }, progress: { _ in nil }))
        let window = hostedWindow(host, frame: NSRect(x: 0, y: 0, width: 820, height: 640))
        window.level = .belowDesktop
        window.makeKeyAndOrderFront(nil)
        defer { window.close() }
        try await eventually { window.isVisible && host.bounds.width > 0 }

        func field(in view: NSView, named name: String) -> NSTextField? {
            if let text = view as? NSTextField, text.isEditable, text.stringValue == name { return text }
            for child in view.subviews {
                if let found = field(in: child, named: name) { return found }
            }
            return nil
        }
        func edit(_ replacement: String) async throws -> NSTextField {
            model.editName(source)
            let name = model.nameDraft
            try await eventually {
                host.layoutSubtreeIfNeeded()
                return field(in: host, named: name)?.currentEditor() != nil
            }
            let text = try XCTUnwrap(field(in: host, named: name))
            let editor = try XCTUnwrap(text.currentEditor() as? NSTextView)
            XCTAssertTrue(window.firstResponder === editor)
            editor.enabledTextCheckingTypes = 0
            editor.insertText(replacement, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
            try await eventually { model.nameDraft == replacement && text.stringValue == replacement }
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            XCTAssertTrue(window.firstResponder === editor)
            // SwiftUI reconfigures text checking during layout.
            editor.enabledTextCheckingTypes = 0
            return text
        }
        func send(_ key: String, code: UInt16) throws {
            let event = try XCTUnwrap(
                NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                    context: nil, characters: key, charactersIgnoringModifiers: key, isARepeat: false, keyCode: code))
            window.sendEvent(event)
        }
        let submitted = try await edit("Return name")
        try send("\r", code: 36)
        try await eventually { model.editingID == nil && submitted.window == nil }
        XCTAssertEqual(model.customNames[source.id], "Return name")
        XCTAssertTrue(requests.isEmpty)
        let cancelled = try await edit("Discard this")
        try send("\u{1b}", code: 53)
        try await eventually { model.editingID == nil && cancelled.window == nil }
        XCTAssertEqual(model.customNames[source.id], "Return name")
        XCTAssertTrue(window.isVisible)
        XCTAssertFalse(closed)
        XCTAssertTrue(requests.isEmpty)
        _ = try await edit("Save this")
        try await PreviewFixtures.withAccessibilityEnabled {
            try await HostedControl.press(String(localized: "Download"), in: host)
        }
        try await eventually { !requests.isEmpty }
        XCTAssertEqual(requests.flatMap(\.selections).map(\.customName), ["Save this"])
        XCTAssertNil(model.editingID)
    }

    func testDownloadOmissionsAppearAsDecisionsInActivity() {
        let outcome = BatchOutcome(
            batchID: UUID(), operation: .folderDownloadMedia, inputs: [[], []],
            outcomes: Array(repeating: .failed(.invalidInput(.unpreservedStreams([.audio, .subtitle]))), count: 2),
            clipboardText: nil, reportText: nil, record: nil, historyFailed: false,
            details: [ItemDetails(), ItemDetails()])
        let result = ActivityResult(outcome, fileNames: ["One", "Two"])
        XCTAssertEqual(result.status, .awaitingConfirmation)
        XCTAssertEqual(result.confirmations.map(\.file), ["One", "Two"])
        XCTAssertTrue(result.problems.isEmpty)
    }

    func testDiagnosticsRetainOnlyTheFirstRealDownloadFailure() async throws {
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = false
        let jobs = JobCenter(
            engine: try JobEngine(supportDirectory: makeTemporaryFolder(), concurrency: 1),
            settings: settings, notifier: BatchNotifier(settings: settings))
        let decision = WorkItem(inputs: []) { _ in throw EngineError.invalidInput(.unpreservedStreams([.audio])) }
        let cancelled = WorkItem(inputs: []) { _ in throw EngineError.cancelled }
        let denied = WorkItem(inputs: []) { _ in throw EngineError.permissionDenied(.downloads) }
        let full = WorkItem(inputs: []) { _ in throw EngineError.protectionDiskFull }
        _ = await jobs.run(batch: Batch(operation: .folderDownloadMedia, items: [decision, cancelled, denied, full]))
            .value
        XCTAssertEqual(jobs.recentDownloadFailure, .permissionDenied)
        _ = await jobs.run(batch: Batch(operation: .folderDownloadMedia, items: [decision, cancelled])).value
        _ = await jobs.run(batch: Batch(operation: .folderRename, items: [full])).value
        XCTAssertEqual(jobs.recentDownloadFailure, .permissionDenied)
    }

    func testClosingActivityRetainsDownloadsUntilGroupIsDeclined() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let downloader = try MediaDownloader(tools: tools)
        let page = try XCTUnwrap(URL(string: "https://example.com/video"))
        let analysis = try await downloader.analyze(urls: [page])
        let source = try XCTUnwrap(analysis.sources.first)
        let receipt = #"{"id":"fixture","title":"Fixture","webpage_url":"https://example.com/video"}"#
        try Data("#!/bin/sh\necho '\(receipt)' > selected.json\necho video > download.mp4\n".utf8).write(
            to: tools.python)
        let probe = #"{"streams":[{"codec_type":"video","nb_read_packets":"1"},{"codec_type":"subtitle"}]}"#
        try Data("#!/bin/sh\necho '\(probe)'\n".utf8).write(to: tools.ffprobe)
        let store = SettingsStore(defaults: try makeIsolatedDefaults())
        store.notificationsEnabled = false
        let notifier = BatchNotifier(settings: store)
        let jobs = JobCenter(
            engine: try JobEngine(supportDirectory: root.appending(path: "support"), concurrency: 1),
            settings: store, notifier: notifier)
        let activity = ActivityWindow(jobs: jobs, notifier: notifier)
        jobs.onStart = { [weak activity] in activity?.started($0) }
        jobs.showsFinished = { [weak activity] in activity?.finished($0, outcome: $1) ?? false }
        let request = MediaDownloadRequest(
            destination: root, selections: Array(repeating: .init(source: source, format: .mp4), count: 3))
        let (id, task) = try jobs.runDownload(request, tools: tools)
        _ = await task.value
        XCTAssertTrue(jobs.active.isEmpty)
        let registry = root.appending(path: "support/staging.json")
        let inputs = try JSONDecoder().decode([String].self, from: Data(contentsOf: registry)).map {
            URL(filePath: $0).appending(path: "download.mp4")
        }
        XCTAssertEqual(inputs.count, 3)
        let panel = try XCTUnwrap(
            NSApp.windows.first { $0.title == String(localized: "MacEase Activity") && $0.isVisible })
        panel.displayIfNeeded()
        XCTAssertEqual(NSApp.activationPolicy(), .accessory)
        XCTAssertFalse(NSApp.isActive)
        XCTAssertFalse(activity.windowShouldClose(panel))
        XCTAssertFalse(panel.isVisible)
        XCTAssertEqual(jobs.downloadSessions[id]?.pending.count, 3)
        XCTAssertTrue(inputs.allSatisfy { FileManager.default.fileExists(atPath: $0.path) })
        jobs.resolveDownloads(id, indices: [0, 1, 2], approve: false)
        XCTAssertTrue(inputs.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: "Fixture.mp4").path))
        activity.dismissBatch(id)
    }

    func testAdditionalDownloadFormatsRememberQualityOnlyWhenSupported() async throws {
        let root = try fixtureFolder()
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        let model = MediaDownloadModel(destination: root, settings: settings)
        XCTAssertTrue(MediaDownloadKind.video.formats.contains(.mov))
        XCTAssertTrue(MediaDownloadKind.audio.formats.contains(.aiff))
        XCTAssertTrue(MediaDownloadKind.audio.formats.contains(.opus))
        model.format = .mov
        model.kind = .audio
        model.format = .mp3
        model.audioBitrate = 320
        model.format = .opus
        XCTAssertNil(model.audioBitrate)
        model.audioBitrate = 128
        await model.close()
        let reopened = MediaDownloadModel(destination: root, settings: settings)
        XCTAssertEqual(reopened.format, .opus)
        XCTAssertEqual(reopened.audioBitrate, 128)
        reopened.format = .aiff
        XCTAssertNil(reopened.audioBitrate)
        reopened.kind = .video
        XCTAssertEqual(reopened.format, .mov)
        await reopened.close()
    }

    func testDownloadChoicesSurviveReopeningWithoutChangingOtherWindows() async throws {
        let root = try fixtureFolder()
        let defaults = try makeIsolatedDefaults()
        func open() -> MediaDownloadModel {
            MediaDownloadModel(destination: root, settings: SettingsStore(defaults: defaults))
        }
        let first = open()
        let other = open()
        XCTAssertEqual(first.kind, .video)
        XCTAssertEqual(first.format, .source)
        first.kind = .audio
        XCTAssertEqual(first.format, .audio)
        first.format = .mp3
        first.audioBitrate = 320
        first.subtitleFormat = .srt
        first.kind = .images
        XCTAssertEqual(first.format, .source)
        first.kind = .video
        XCTAssertEqual(first.format, .source)
        first.format = .mp4
        first.urls = "https://example.com/private"
        XCTAssertEqual(other.format, .source)
        await first.close()
        let reopened = open()
        XCTAssertEqual(reopened.kind, .video)
        XCTAssertEqual(reopened.format, .mp4)
        XCTAssertEqual(reopened.urls, "")
        reopened.kind = .audio
        XCTAssertEqual(reopened.format, .mp3)
        XCTAssertEqual(reopened.audioBitrate, 320)
        XCTAssertEqual(reopened.subtitleFormat, .srt)
        await reopened.close()
        let music = open()
        XCTAssertEqual(music.kind, .audio)
        XCTAssertEqual(music.format, .mp3)
        music.kind = .video
        XCTAssertEqual(music.format, .mp4)
        music.kind = .images
        let gallery = open()
        XCTAssertEqual(gallery.kind, .images)
        XCTAssertEqual(gallery.format, .source)
        SettingsStore(defaults: defaults).resetAll()
        let reset = open()
        XCTAssertEqual(reset.kind, .video)
        XCTAssertEqual(reset.format, .source)
        reset.kind = .audio
        XCTAssertEqual(reset.format, .audio)
        XCTAssertNil(reset.audioBitrate)
        XCTAssertEqual(reset.subtitleFormat, .vtt)
        var invalid = MediaDownloadModel.Choices()
        invalid.video = .wav
        invalid.audio = .mkv
        invalid.audioBitrate = 999
        SettingsStore(defaults: defaults).remember(invalid, for: .folderDownloadMedia)
        let repaired = open()
        XCTAssertEqual(repaired.format, .source)
        repaired.kind = .audio
        XCTAssertEqual(repaired.format, .audio)
        XCTAssertNil(repaired.audioBitrate)
        await repaired.close()
        for model in [reset, music, gallery, other] { await model.close() }
    }

    func testReturnDownloadsListedResultsButAnalyzesEditedURLs() async throws {
        let root = try fixtureFolder()
        let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root))
        addTeardownBlock { await model.close() }
        var requests: [MediaDownloadRequest] = []
        var results: [ItemOutcome] = [.failed(.decodeFailed("fixture")), .succeeded(outputs: [root], warnings: [])]
        let start: MediaDownloadModel.StartDownloads = { request in
            requests.append(request)
            let result = results.removeFirst()
            let batchID = UUID()
            let task = Task<BatchOutcome?, Never> {
                BatchOutcome(
                    batchID: batchID, operation: .folderDownloadMedia, inputs: [[]], outcomes: [result],
                    clipboardText: nil, reportText: nil, record: nil, historyFailed: false, details: [ItemDetails()])
            }
            return (batchID, task)
        }

        model.urls = "https://example.com/video"
        model.submitURLs(start)
        try await eventually { !model.sources.isEmpty }
        XCTAssertTrue(requests.isEmpty)

        XCTAssertTrue(model.urls.isEmpty)
        model.urls = "https://example.com/other"
        XCTAssertEqual(model.sources.map(\.title), ["Fixture"])
        model.submitURLs(start)
        XCTAssertTrue(model.isAnalyzing)
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.sources.map(\.title), ["Fixture"])
        XCTAssertTrue(model.urls.isEmpty)
        XCTAssertTrue(requests.isEmpty)

        let selected = try XCTUnwrap(model.sources.first)
        model.editName(selected)
        model.nameDraft = "再試行"
        model.submitURLs(start)
        XCTAssertTrue(requests.isEmpty)
        model.submitURLs(start)
        XCTAssertEqual(requests.map(\.selections.count), [1])
        XCTAssertEqual(requests.first?.selections.first?.customName, "再試行")
        XCTAssertTrue(model.customNames.isEmpty)
        XCTAssertEqual(requests.first?.destination, root)
        XCTAssertTrue(model.urls.isEmpty)
        let download = try XCTUnwrap(model.downloads.first)
        XCTAssertEqual(model.status(of: download, progress: nil), .queued)
        var running = JobCenter.ActiveBatch(
            id: UUID(), batchID: download.batchID, operation: .folderDownloadMedia, fileNames: ["Fixture"])
        running.itemPhases = [.downloading]
        running.stageFractions = [0.4]
        XCTAssertEqual(model.status(of: download, progress: running), .running(.downloading, fraction: 0.4))
        running.itemOutcomes = [.skipped(.alreadyDone)]
        XCTAssertEqual(
            model.status(of: download, progress: running),
            .skipped(UserMessages.describe(.alreadyDone, file: "Fixture")))
        model.retry(download.id, progress: running, start)
        XCTAssertEqual(requests.count, 1)

        try await eventually { model.downloads.first?.outcome != nil }
        XCTAssertEqual(
            model.status(of: try XCTUnwrap(model.downloads.first), progress: nil),
            .failed(UserMessages.describeDownloadFailure(.decodeFailed("fixture"), title: "Fixture")))
        model.retry(download.id, start)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests.last?.selections, requests.first?.selections)
        XCTAssertEqual(model.downloads.count, 1)
        try await eventually { model.downloads.first?.outcome != nil }
        XCTAssertEqual(model.status(of: try XCTUnwrap(model.downloads.first), progress: nil), .done([root]))
    }

    func testNewLinksKeepPendingEditsAndRemoveOnlyTheRequestedRow() async throws {
        let root = try fixtureFolder()
        let tools = try distinctTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        var requests: [MediaDownloadRequest] = []
        let start: MediaDownloadModel.StartDownloads = {
            requests.append($0); return (UUID(), Task { nil })
        }
        func add(_ name: String) async throws {
            model.editURLs("https://example.com/" + name)
            model.submitURLs(start)
            XCTAssertEqual(model.urls, "")
            try await eventually { !model.isAnalyzing }
        }
        try await add("first")
        let first = try XCTUnwrap(model.sources.first)
        model.setVideoRanges([1..<4], for: first)
        model.editName(first)
        model.nameDraft = "Keep"
        model.commitName()
        try await add("second")
        try await add("first")
        XCTAssertEqual(model.selectedSources.map(\.title), ["first", "second"])
        let second = try XCTUnwrap(model.sources.last)
        model.editName(second)
        model.removeSources([second.id])
        XCTAssertNil(model.editingID)
        XCTAssertEqual(model.selectedSources, [first])
        try await add("second")
        XCTAssertEqual(model.sources.map(\.title), ["first", "second"])
        model.selectedIDs.remove(second.id)
        XCTAssertTrue(requests.isEmpty)
        model.submitURLs(start)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(requests.first?.selections.map(\.source), [first])
        XCTAssertEqual(requests.first?.selections.first?.customName, "Keep")
        XCTAssertEqual(requests.first?.selections.first?.videoRanges, [1..<4])
        XCTAssertEqual(model.sources, [second])
        model.removeSources([second.id])
        model.submitURLs(start)
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(model.downloads.count, 1)
    }

    func testFailedSubtitleSaveWithRetainedVideoCannotBeRetried() async throws {
        let root = try fixtureFolder()
        let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root, count: 2))
        addTeardownBlock { await model.close() }
        model.urls = "https://example.com/list"
        model.analyze()
        try await eventually { model.sources.count == 2 }
        model.selectedIDs = Set(model.sources.map(\.id))
        let video = root.appending(path: "Fixture.mp4")
        try Data("video".utf8).write(to: video)
        var details = ItemDetails()
        details.outputStamps[video] = try FileStamp(of: video)
        let batchID = UUID()
        let failure = ItemOutcome.failed(.commitFailed("subtitle"))
        let result = BatchOutcome(
            batchID: batchID, operation: .folderDownloadMedia, inputs: [[], []], outcomes: [failure, failure],
            clipboardText: nil, reportText: nil, record: nil, historyFailed: false, details: [details, ItemDetails()])
        model.download { request in
            let receipt = MediaDownloadReceipt(dimensions: nil, videoCodec: "h264", audioCodec: nil)
            request.receipts.withLock {
                $0[0] = receipt
                $0[1] = receipt
            }
            return (batchID, Task { result })
        }
        let row = try XCTUnwrap(model.downloads.first)
        var progress = JobCenter.ActiveBatch(
            id: UUID(), batchID: batchID, operation: .folderDownloadMedia, fileNames: ["A", "B"])
        progress.itemOutcomes = [failure, failure]
        XCTAssertFalse(model.canRetry(row, progress: progress))
        try await eventually { model.downloads.first?.outcome == failure }
        let finished = try XCTUnwrap(model.downloads.first)
        guard case .failed = model.status(of: finished, progress: nil) else { return XCTFail("Missing failure") }
        XCTAssertFalse(model.canRetry(finished, progress: nil))
        XCTAssertTrue(model.canRetry(try XCTUnwrap(model.downloads.last), progress: nil))
        model.retry(finished.id) { _ in
            XCTFail("Retry would save a duplicate video")
            throw CancellationError()
        }
        XCTAssertEqual(model.downloads.first?.batchID, batchID)
    }

    private func selectedDownloads(in root: URL, count: Int) async throws -> MediaDownloadModel {
        let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root, count: count))
        addTeardownBlock { await model.close() }
        model.urls = "https://example.com/list"
        model.analyze()
        try await eventually { model.sources.count == count }
        model.selectedIDs = Set(model.sources.map(\.id))
        return model
    }

    func testReusedOutputPathKeepsDownloadOrderThroughPendingRenamesAndUndo() async throws {
        let root = try fixtureFolder().resolvingSymlinksInPath()
        let model = try await selectedDownloads(in: root, count: 3)
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = false
        let engine = try JobEngine(supportDirectory: root.appending(path: "support"), concurrency: 4)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        jobs.downloadRenames[UUID()] = model.applyRenamedURLs
        let held = AsyncStream<Void>.makeStream()
        defer { held.continuation.finish() }
        let shared = root.appending(path: "Shared.mp4")
        let middle = root.appending(path: "Middle.mp4")
        let work = [shared, middle, shared].enumerated().map { index, output in
            WorkItem(inputs: []) { context in
                if index == 2 { for await _ in held.stream { break } }
                let staged = try context.stagingURL(for: root, name: output.lastPathComponent)
                try Data("row-\(index)".utf8).write(to: staged)
                return .created(
                    in: root, outputs: [.init(url: staged, name: output.lastPathComponent, check: .text(.utf8))])
            }
        }
        let batch = Batch(operation: .folderDownloadMedia, items: work)
        model.download { _ in (batch.id, jobs.run(batch: batch)) }
        try await eventually { jobs.active.first { $0.batchID == batch.id }?.completedItems == 2 }
        let progress = try XCTUnwrap(jobs.active.first { $0.batchID == batch.id })
        let first = try XCTUnwrap(model.downloads.first)
        XCTAssertEqual(model.finderURLs(for: first.id, progress: progress), [shared])
        let next = root.appending(path: "Intermediate.mp4")
        let final = root.appending(path: "First.mp4")
        let extra = root.appending(path: "Temporary.mp4")
        for (from, to) in [(shared, next), (next, final), (final, extra)] {
            let rename = OperationRequest(
                op: .folderRename, options: .rename([.init(url: from, newName: to.lastPathComponent)]), inputs: [from])
            let result = await jobs.run(rename).value
            let id = try XCTUnwrap(result?.record?.id)
            XCTAssertEqual(model.finderURLs(for: first.id, progress: progress), [to])
            if to == extra {
                let restored = try await jobs.undoBatch(id)
                XCTAssertEqual(restored, [.restored])
            }
        }
        XCTAssertEqual(model.finderURLs(for: first.id, progress: progress), [final])
        XCTAssertFalse(model.canRenameDownloads)
        try await engine.history.clear()
        held.continuation.finish()
        try await eventually { model.canRenameDownloads }
        let targets = model.downloadedRenameTargets().map(\.primary)
        XCTAssertEqual(targets, [final, middle, shared])
        XCTAssertEqual(try targets.map { try String(contentsOf: $0, encoding: .utf8) }, ["row-0", "row-1", "row-2"])
        XCTAssertEqual(model.finderURLs(for: first.id, progress: nil), [final])
        XCTAssertEqual(model.downloads.first?.displayName, "First.mp4")
    }

    func testReusedPathExcludesExternalMovesAndConflictingOrAmbiguousReceipts() async throws {
        let root = try fixtureFolder()
        let model = try await selectedDownloads(in: root, count: 8)
        let shared = root.appending(path: "Shared.mp4")
        let middle = root.appending(path: "Middle.mp4")
        let disputed = root.appending(path: "Disputed.mp4")
        let duplicate = root.appending(path: "Duplicate.mp4")
        for url in [shared, middle, disputed, duplicate] { try Data("first".utf8).write(to: url) }
        let first = try FileStamp(of: shared, includingIdentity: true)
        try FileManager.default.moveItem(at: shared, to: root.appending(path: "Moved.mp4"))
        try Data("last".utf8).write(to: shared)
        let last = try FileStamp(of: shared, includingIdentity: true)
        let other = try FileStamp(of: middle, includingIdentity: true)
        let repeated = try FileStamp(of: duplicate, includingIdentity: true)
        let record = BatchRecord(
            id: UUID(), operation: .folderDownloadMedia, date: Date(),
            items: [
                .derived(output: shared.path, stamp: first), .derived(output: middle.path, stamp: other),
                .derived(output: shared.path, stamp: last), .derived(output: duplicate.path, stamp: repeated),
                .derived(output: disputed.path, stamp: try FileStamp(of: disputed, includingIdentity: true)),
            ], undone: false)
        let urls = [shared, middle, shared, shared, disputed, duplicate, duplicate, duplicate]
        let stamps: [FileStamp?] = [first, other, last, nil, other, repeated, repeated, nil]
        let details = zip(urls, stamps).map { url, stamp in
            var detail = ItemDetails()
            detail.outputStamps[url] = stamp
            return detail
        }
        let result = BatchOutcome(
            batchID: record.id, operation: .folderDownloadMedia, inputs: urls.map { _ in [] },
            outcomes: urls.map { .succeeded(outputs: [$0], warnings: []) }, clipboardText: nil, reportText: nil,
            record: record, historyFailed: false, details: details)
        model.download { _ in (record.id, Task { result }) }
        try await eventually { model.canRenameDownloads }
        XCTAssertEqual(model.downloadedRenameTargets().map(\.primary), [middle, shared])
        XCTAssertEqual(model.downloads.first?.outputStamps[shared], first)
        XCTAssertTrue(model.downloads.dropFirst(3).allSatisfy { $0.outputStamps.isEmpty })
        XCTAssertTrue(model.finderURLs(for: try XCTUnwrap(model.downloads.first).id, progress: nil).isEmpty)
        XCTAssertEqual(model.finderURLs(for: model.downloads[2].id, progress: nil), [shared])
    }

    func testPendingRenameDoesNotFollowAnotherLinkAtTheReusedPath() async throws {
        let root = try fixtureFolder()
        let model = try await selectedDownloads(in: root, count: 1)
        let original = root.appending(path: "A.mp4")
        let moved = root.appending(path: "B.mp4")
        let other = root.appending(path: "C.mp4")
        try Data("video".utf8).write(to: original)
        let stamp = try FileStamp(of: original, includingIdentity: true)
        let record = BatchRecord(
            id: UUID(), operation: .folderDownloadMedia, date: Date(),
            items: [.derived(output: original.path, stamp: stamp)], undone: false)
        let result = BatchOutcome(
            batchID: record.id, operation: .folderDownloadMedia, inputs: [[]],
            outcomes: [.succeeded(outputs: [original], warnings: [])], clipboardText: nil, reportText: nil,
            record: record, historyFailed: false, details: [ItemDetails()])
        model.download { _ in (record.id, Task { result }) }
        let row = try XCTUnwrap(model.downloads.first)
        var progress = JobCenter.ActiveBatch(
            id: UUID(), batchID: record.id, operation: .folderDownloadMedia, fileNames: ["A"])
        progress.itemOutcomes = result.outcomes
        progress.downloadStamps[0] = [original: stamp]
        try FileManager.default.moveItem(at: original, to: moved)
        model.applyRenamedURLs([original: moved])
        XCTAssertEqual(model.finderURLs(for: row.id, progress: progress), [moved])
        try FileManager.default.linkItem(at: moved, to: original)
        try FileManager.default.moveItem(at: original, to: other)
        model.applyRenamedURLs([original: other])
        XCTAssertTrue(model.finderURLs(for: row.id, progress: progress).isEmpty)
        try await eventually { model.downloads.first?.outcome != nil }
        XCTAssertTrue(model.finderURLs(for: row.id, progress: nil).isEmpty)
        XCTAssertTrue(model.downloadedRenameTargets().isEmpty)
    }

    func testRenamingOnlyMediaPreservesDownloadedSubtitleLanguage() async throws {
        let root = try fixtureFolder()
        let model = try await selectedDownloads(in: root, count: 1)
        model.subtitle = try XCTUnwrap(model.subtitles.first { $0.language == "ja" })
        let movie = root.appending(path: "Title.mp4")
        let captions = root.appending(path: "Title.ja.vtt")
        let outputs = [movie, captions]
        for url in outputs { try Data(url.lastPathComponent.utf8).write(to: url) }
        let record = BatchRecord(
            id: UUID(), operation: .folderDownloadMedia, date: Date(),
            items: try outputs.map { .derived(output: $0.path, stamp: try FileStamp(of: $0, includingIdentity: true)) },
            undone: false)
        let result = BatchOutcome(
            batchID: record.id, operation: .folderDownloadMedia, inputs: [[]],
            outcomes: [.succeeded(outputs: outputs, warnings: [])], clipboardText: nil, reportText: nil,
            record: record, historyFailed: false, details: [ItemDetails()])
        model.download { _ in (record.id, Task { result }) }
        try await eventually { model.canRenameDownloads }
        var current = movie
        for name in ["Title.ja.mp4", "Other.mp4"] {
            let moved = root.appending(path: name)
            try FileManager.default.moveItem(at: current, to: moved)
            model.applyRenamedURLs([current: moved])
            let inventory = try RenameInventory(
                scope: .downloadedItems(model.downloadedRenameTargets()), settings: FolderSettings())
            let preview = try inventory.preview(sequence: .init())
            XCTAssertEqual(preview.changes.map(\.source), [moved, captions])
            XCTAssertEqual(preview.changes.map(\.destinationName), ["1.mp4", "1.ja.vtt"])
            current = moved
        }
    }

    func testFolderRenameAndUndoFollowOnlyVerifiedDescendants() async throws {
        let root = try fixtureFolder().resolvingSymlinksInPath()
        let model = try await selectedDownloads(in: root, count: 2)
        let folder = root.appending(path: "Media", directoryHint: .isDirectory)
        let renamed = root.appending(path: "Renamed", directoryHint: .isDirectory)
        let video = folder.appending(path: "day/Title.mp4")
        let captions = folder.appending(path: "day/Title.en.vtt")
        let other = root.appending(path: "Media Extra/Other.mp4")
        let alias = root.appending(path: "Renamed Extra/Other.mp4")
        for url in [video, other, alias] {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        for url in [video, captions, other] { try Data(url.lastPathComponent.utf8).write(to: url) }
        try FileManager.default.linkItem(at: other, to: alias)
        let record = BatchRecord(
            id: UUID(), operation: .folderDownloadMedia, date: Date(),
            items: try [video, captions, other].map {
                .derived(output: $0.path, stamp: try FileStamp(of: $0, includingIdentity: true))
            }, undone: false)
        let result = BatchOutcome(
            batchID: record.id, operation: .folderDownloadMedia, inputs: [[], []],
            outcomes: [
                .succeeded(outputs: [video, captions], warnings: []), .succeeded(outputs: [other], warnings: []),
            ],
            clipboardText: nil, reportText: nil, record: record, historyFailed: false,
            details: [ItemDetails(), ItemDetails()])
        model.download { _ in (record.id, Task { result }) }
        try await eventually { model.canRenameDownloads }
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = false
        let engine = try JobEngine(supportDirectory: root.appending(path: "support"), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        jobs.downloadRenames[UUID()] = model.applyRenamedURLs
        let rename = OperationRequest(
            op: .folderRename, options: .rename([.init(url: folder, newName: renamed.lastPathComponent)]),
            inputs: [folder])
        let movedVideo = renamed.appending(path: "day/Title.mp4")
        let movedCaptions = renamed.appending(path: "day/Title.en.vtt")
        let first = try XCTUnwrap(model.downloads.first).id
        let moved = await jobs.run(rename).value
        let id = try XCTUnwrap(moved?.record?.id)
        XCTAssertEqual(model.downloadedRenameTargets().map(\.primary), [movedVideo, other])
        XCTAssertEqual(model.downloadedRenameTargets().first?.sidecars, [movedCaptions])
        XCTAssertEqual(model.finderURLs(for: first, progress: nil), [movedVideo, movedCaptions])
        let restored = try await jobs.undoBatch(id)
        XCTAssertEqual(restored, [.restored])
        XCTAssertEqual(model.downloadedRenameTargets().map(\.primary), [video, other])
        XCTAssertEqual(model.finderURLs(for: first, progress: nil), [video, captions])

        try Data("replacement".utf8).write(to: captions, options: .atomic)
        _ = await jobs.run(rename).value
        XCTAssertEqual(model.downloadedRenameTargets().first?.sidecars, [])
        XCTAssertNil(model.downloads.first?.outputStamps[movedCaptions])
        XCTAssertEqual(model.finderURLs(for: first, progress: nil), [movedVideo])
    }

    func testRenameUsesSavedRowsAndUpdatesFinderTargetsThroughUndo() async throws {
        let root = try fixtureFolder().resolvingSymlinksInPath()
        let tools = try fakeTools(in: root, count: 4)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        model.urls = "https://example.com/list"
        model.analyze()
        try await eventually { model.sources.count == 4 }
        model.selectedIDs = Set(model.sources.map(\.id))
        let video = root.appending(path: "Z.mp4")
        let subtitle = root.appending(path: "Z.ja.vtt")
        let other = root.appending(path: "A.mkv")
        let unstamped = root.appending(path: "NoRecord.mp4")
        for url in [video, subtitle, other, unstamped] { try Data(url.lastPathComponent.utf8).write(to: url) }
        let first = ItemOutcome.succeeded(outputs: [video, subtitle], warnings: [.videoToneMappedToSDR])
        let failure = ItemOutcome.failed(.protectionDiskFull)
        let last = ItemOutcome.succeeded(outputs: [other], warnings: [])
        let videoStamp = try FileStamp(of: video, includingIdentity: true)
        let subtitleStamp = try FileStamp(of: subtitle, includingIdentity: true)
        let otherStamp = try FileStamp(of: other, includingIdentity: true)
        let record = BatchRecord(
            id: UUID(), operation: .folderDownloadMedia, date: Date(),
            items: [
                .derived(output: video.path, stamp: videoStamp), .derived(output: subtitle.path, stamp: subtitleStamp),
                .derived(output: other.path, stamp: otherStamp),
            ], undone: false)
        var details = ItemDetails()
        details.outputStamps = [video: videoStamp, subtitle: subtitleStamp]
        var missingRecord = ItemDetails()
        missingRecord.outputStamps[unstamped] = try FileStamp(of: unstamped, includingIdentity: true)
        let result = BatchOutcome(
            batchID: record.id, operation: .folderDownloadMedia, inputs: [[], [], [], []],
            outcomes: [first, failure, last, .succeeded(outputs: [unstamped], warnings: [])],
            clipboardText: nil, reportText: nil, record: record, historyFailed: false,
            details: [details, ItemDetails(), ItemDetails(), missingRecord])
        model.download { _ in (result.batchID, Task { result }) }
        XCTAssertFalse(model.canRenameDownloads)
        XCTAssertTrue(model.downloadedRenameTargets().isEmpty)
        try await eventually { model.canRenameDownloads }
        let targets = model.downloadedRenameTargets()
        XCTAssertEqual(targets.map(\.primary), [video, other])
        XCTAssertTrue(try XCTUnwrap(model.downloads.last).outputStamps.isEmpty)
        XCTAssertEqual(targets.first?.sidecars, [subtitle])
        XCTAssertEqual(targets.first?.stamps, details.outputStamps)
        XCTAssertEqual(targets.last?.stamps[other], try FileStamp(of: other, includingIdentity: true))
        XCTAssertEqual(model.downloads.first?.displayName, "Z.mp4")
        var requested: [DownloadedRenameTarget]?
        model.onRequestRename = { requested = $0 }
        let failed = try XCTUnwrap(model.downloads.first { $0.outcome == failure })
        model.retry(failed.id) { _ in (UUID(), Task { nil }) }
        XCTAssertFalse(model.canRenameDownloads)
        XCTAssertEqual(model.downloadedRenameTargets(), targets)
        model.requestRename()
        XCTAssertNil(requested)
        try await eventually { model.canRenameDownloads }
        model.requestRename()
        XCTAssertEqual(requested, targets)
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = false
        let engine = try JobEngine(supportDirectory: makeTemporaryFolder(), concurrency: 1)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        jobs.downloadRenames[UUID()] = model.applyRenamedURLs
        let inventory = try RenameInventory(scope: .downloadedItems(targets), settings: FolderSettings())
        let changes = try inventory.preview(sequence: .init()).changes
        let request = OperationRequest(
            op: .folderRename, options: .sequentialRename(changes), inputs: changes.map(\.source))
        let renamed = await jobs.run(request).value
        let renameRecord = try XCTUnwrap(renamed?.record)
        let numbered = root.appending(path: "1.mp4")
        let captions = root.appending(path: "1.ja.vtt")
        let second = root.appending(path: "2.mkv")
        XCTAssertEqual(try Data(contentsOf: numbered), Data("Z.mp4".utf8))
        XCTAssertEqual(try Data(contentsOf: captions), Data("Z.ja.vtt".utf8))
        let row = try XCTUnwrap(model.downloads.first)
        XCTAssertEqual(row.displayName, "1.mp4")
        XCTAssertEqual(row.outcome, .succeeded(outputs: [numbered, captions], warnings: [.videoToneMappedToSDR]))
        XCTAssertEqual(row.outputStamps, [numbered: videoStamp, captions: subtitleStamp])
        XCTAssertEqual(model.status(of: row, progress: nil), .done([numbered, captions]))
        XCTAssertEqual(model.downloadedRenameTargets().map(\.primary), [numbered, second])
        let restored = try await jobs.undoBatch(renameRecord.id)
        XCTAssertEqual(restored, [.restored, .restored, .restored])
        XCTAssertEqual(try Data(contentsOf: video), Data("Z.mp4".utf8))
        XCTAssertEqual(try Data(contentsOf: subtitle), Data("Z.ja.vtt".utf8))
        let original = try XCTUnwrap(model.downloads.first)
        XCTAssertEqual(original.displayName, "Z.mp4")
        XCTAssertEqual(model.status(of: original, progress: nil), .done([video, subtitle]))
        XCTAssertEqual(original.outcome, first)
        XCTAssertEqual(model.downloadedRenameTargets(), targets)

        let next = await jobs.run(request).value
        let nextID = try XCTUnwrap(next?.record?.id)
        try Data("occupied".utf8).write(to: subtitle, options: .withoutOverwriting)
        let partial = try await jobs.undoBatch(nextID)
        XCTAssertEqual(partial.count, 3)
        XCTAssertEqual(partial.filter { $0 == .restored }.count, 1)
        XCTAssertEqual(model.downloadedRenameTargets().map(\.primary), [numbered, other])
        XCTAssertEqual(
            model.status(of: try XCTUnwrap(model.downloads.first), progress: nil), .done([numbered, captions]))
        XCTAssertEqual(try Data(contentsOf: subtitle), Data("occupied".utf8))
    }

    func testOpenWindowFollowsFinderEditNameAndConsecutiveUndosWithoutRequestingRename() async throws {
        let root = try fixtureFolder().resolvingSymlinksInPath()
        let support = root.appending(path: "support")
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        settings.notificationsEnabled = false
        let jobs = JobCenter(
            engine: try JobEngine(supportDirectory: support, concurrency: 1),
            settings: settings, notifier: BatchNotifier(settings: settings))
        let organization = OrganizationController(jobs: jobs, store: settings, supportDirectory: support)
        let panels = PanelCoordinator(jobs: jobs, store: settings, organization: organization)
        let existing = Set(HostConfiguration.registeredCompanionWindows())
        let model = panels.showMediaDownload(root, tools: try fakeTools(in: root))
        let window = try XCTUnwrap(HostConfiguration.registeredCompanionWindows().first { !existing.contains($0) })
        defer { if window.isVisible { window.close() } }
        XCTAssertEqual(jobs.downloadRenames.count, 1)
        model.urls = "https://example.com/video"
        model.analyze()
        try await eventually { model.canDownload }
        let original = root.appending(path: "Title.mp4")
        let numbered = root.appending(path: "1.mp4")
        let clip = root.appending(path: "clip-1.mp4")
        try Data("video".utf8).write(to: original)
        let stamp = try FileStamp(of: original, includingIdentity: true)
        let download = BatchRecord(
            id: UUID(), operation: .folderDownloadMedia, date: Date(),
            items: [.derived(output: original.path, stamp: stamp)], undone: false)
        let result = BatchOutcome(
            batchID: download.id, operation: .folderDownloadMedia, inputs: [[]],
            outcomes: [.succeeded(outputs: [original], warnings: [])], clipboardText: nil, reportText: nil,
            record: download, historyFailed: false, details: [ItemDetails()])
        model.download { _ in (download.id, Task { result }) }
        try await eventually { model.canRenameDownloads }

        let inventory = try RenameInventory(
            scope: .downloadedItems(model.downloadedRenameTargets()), settings: FolderSettings())
        let changes = try inventory.preview(sequence: .init()).changes
        let first = await jobs.run(
            OperationRequest(op: .folderRename, options: .sequentialRename(changes), inputs: [original])
        ).value
        let firstID = try XCTUnwrap(first?.record?.id)
        XCTAssertEqual(model.downloads.first?.displayName, "1.mp4")
        let edit = OperationRequest(
            op: .folderRename, options: .rename([.init(url: numbered, newName: clip.lastPathComponent)]),
            inputs: [numbered])
        let second = await jobs.run(edit).value
        let secondID = try XCTUnwrap(second?.record?.id)
        let renamed = try XCTUnwrap(model.downloads.first)
        XCTAssertEqual(renamed.displayName, "clip-1.mp4")
        XCTAssertEqual(model.status(of: renamed, progress: nil), .done([clip]))

        var restores: [URL] = []
        let observer = UUID()
        jobs.downloadRenames[observer] = { restores.append(contentsOf: $0.values) }
        jobs.undo(secondID)
        jobs.undo(secondID)
        jobs.undo(firstID)
        try await jobs.prepareForTermination()
        XCTAssertEqual(restores, [numbered, original])
        XCTAssertEqual(try Data(contentsOf: original), Data("video".utf8))
        let restored = try XCTUnwrap(model.downloads.first)
        XCTAssertEqual(restored.displayName, "Title.mp4")
        XCTAssertEqual(model.status(of: restored, progress: nil), .done([original]))
        XCTAssertEqual(model.downloadedRenameTargets().map(\.primary), [original])
        jobs.downloadRenames[observer] = nil
        window.close()
        try await eventually { jobs.downloadRenames.isEmpty }
    }

    func testRenameRejectsMissingSidecarIdentitiesAndImpostorsButFollowsTheSameInode() async throws {
        let root = try fixtureFolder()
        let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root))
        addTeardownBlock { await model.close() }
        model.urls = "https://example.com/video"
        model.analyze()
        try await eventually { model.canDownload }
        let video = root.appending(path: "Video.mp4")
        let sidecar = root.appending(path: "Video.ja.vtt")
        let unstamped = root.appending(path: "Video.en.vtt")
        let destination = root.appending(path: "Renamed.mp4")
        let outputs = [video, sidecar, unstamped]
        for url in outputs { try Data("saved".utf8).write(to: url) }
        let stamp = try FileStamp(of: video, includingIdentity: true)
        let record = BatchRecord(
            id: UUID(), operation: .folderDownloadMedia, date: Date(),
            items: [
                .derived(output: video.path, stamp: stamp),
                .derived(output: sidecar.path, stamp: try FileStamp(of: sidecar, includingIdentity: true)),
                .derived(output: unstamped.path, stamp: try FileStamp(of: unstamped, includingIdentity: false)),
            ], undone: false)
        let result = BatchOutcome(
            batchID: record.id, operation: .folderDownloadMedia, inputs: [[]],
            outcomes: [.succeeded(outputs: outputs, warnings: [])], clipboardText: nil, reportText: nil,
            record: record, historyFailed: false, details: [ItemDetails()])
        model.download { _ in (record.id, Task { result }) }
        try await eventually { model.canRenameDownloads }
        XCTAssertEqual(model.downloadedRenameTargets().first?.sidecars, [sidecar])
        XCTAssertNil(model.downloads.first?.outputStamps[unstamped])
        let id = try XCTUnwrap(model.downloads.first).id
        XCTAssertEqual(model.finderURLs(for: id, progress: nil), [video, sidecar])
        try FileManager.default.moveItem(at: video, to: destination)
        try FileManager.default.moveItem(at: sidecar, to: video)
        model.applyRenamedURLs([sidecar: video])
        XCTAssertTrue(model.downloadedRenameTargets().isEmpty, "A subtitle cannot become the primary video")
        try FileManager.default.moveItem(at: video, to: sidecar)
        try FileManager.default.moveItem(at: destination, to: video)
        try Data("other".utf8).write(to: sidecar, options: .atomic)
        XCTAssertEqual(model.downloadedRenameTargets(), [.init(primary: video, stamps: [video: stamp])])
        XCTAssertEqual(model.finderURLs(for: id, progress: nil), [video])
        try FileManager.default.copyItem(at: video, to: destination)
        model.applyRenamedURLs([video: destination])
        XCTAssertEqual(model.downloads.first?.savedFile, video)
        try FileManager.default.removeItem(at: destination)
        try FileManager.default.moveItem(at: video, to: destination)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: destination.path)
        model.applyRenamedURLs([video: destination])
        XCTAssertEqual(model.downloads.first?.savedFile, destination)
        XCTAssertEqual(
            model.downloads.first?.outputStamps[destination], try FileStamp(of: destination, includingIdentity: true))
    }

    func testImageDownloadsRemainExcludedAfterSwitchingBackToVideo() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let script = """
            #!/bin/sh
            case "$*" in
              *--dump-json*) printf '[[2,{"title":"Gallery"}],[3,"http://cdn.invalid/i.jpg",{"extension":"jpg"}]]';;
              *"from gallery_dl import extractor"*) printf '["directlink:"]';;
            esac
            """
        try Data(script.utf8).write(to: tools.python)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        model.kind = .images
        model.urls = "https://example.com/gallery"
        model.analyze()
        try await eventually { model.sources.count == 1 }
        let gallery = try XCTUnwrap(model.sources.first)
        XCTAssertEqual(gallery.galleryCount, 1)
        model.selectedIDs = [gallery.id]
        let result = BatchOutcome(
            batchID: UUID(), operation: .folderDownloadMedia, inputs: [[]],
            outcomes: [.succeeded(outputs: [root], warnings: [])], clipboardText: nil, reportText: nil,
            record: nil, historyFailed: false, details: [ItemDetails()])
        model.download { _ in (result.batchID, Task { result }) }
        model.kind = .video
        try await eventually { model.downloads.first?.outcome != nil }
        XCTAssertFalse(model.hasSavedFiles)
        XCTAssertFalse(model.canRenameDownloads)
        XCTAssertTrue(model.downloadedRenameTargets().isEmpty)
        XCTAssertEqual(model.status(of: try XCTUnwrap(model.downloads.first), progress: nil), .done([root]))
        XCTAssertEqual(model.finderURLs(for: try XCTUnwrap(model.downloads.first).id, progress: nil), [root])
    }

    func testCommitStampProtectsOutputReplacedBeforeBatchCompletion() async throws {
        let root = try fixtureFolder()
        let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root))
        addTeardownBlock { await model.close() }
        model.kind = .audio
        model.urls = "https://example.com/audio"
        model.analyze()
        try await eventually { model.canDownload }
        let audio = root.appending(path: "Title.m4a")
        try Data("first".utf8).write(to: audio)
        let stamp = try FileStamp(of: audio, includingIdentity: true)
        let record = BatchRecord(
            id: UUID(), operation: .folderDownloadMedia, date: Date(),
            items: [.derived(output: audio.path, stamp: stamp)], undone: false)
        try Data("replacement".utf8).write(to: audio, options: .atomic)
        let result = BatchOutcome(
            batchID: record.id, operation: .folderDownloadMedia, inputs: [[]],
            outcomes: [.succeeded(outputs: [audio], warnings: [])], clipboardText: nil, reportText: nil,
            record: record, historyFailed: false, details: [ItemDetails()])
        model.download { _ in (record.id, Task { result }) }
        try await eventually { model.canRenameDownloads }
        XCTAssertTrue(model.downloadedRenameTargets().isEmpty)
        XCTAssertEqual(model.downloads.first?.outputStamps, [audio: stamp])
        model.onRequestRename = { _ in XCTFail("The saved audio was replaced") }
        model.requestRename()
        XCTAssertEqual(model.error, String(localized: "No files to rename."))
        XCTAssertTrue(model.finderURLs(for: try XCTUnwrap(model.downloads.first).id, progress: nil).isEmpty)
        XCTAssertEqual(model.error, UserMessages.describeActivity(ActivityAvailability.unavailable))
        let stale = DownloadedRenameTarget(primary: audio, stamps: [audio: stamp])
        let inventory = try RenameInventory(scope: .downloadedItems([stale]), settings: FolderSettings())
        let preview = try inventory.preview(sequence: .init())
        XCTAssertEqual(preview.excluded, 1)
        XCTAssertFalse(preview.canRun)
    }

    func testItemOutcomesAndRetryArriveBeforeTheBatchFinishes() async throws {
        let root = try fixtureFolder()
        let defaults = try makeIsolatedDefaults()
        let settings = SettingsStore(defaults: defaults)
        settings.notificationsEnabled = false
        let engine = try JobEngine(supportDirectory: root.appending(path: "support"), concurrency: 4)
        let jobs = JobCenter(engine: engine, settings: settings, notifier: BatchNotifier(settings: settings))
        let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root, count: 4))
        addTeardownBlock { await model.close() }
        let held = AsyncStream<Void>.makeStream()
        defer { held.continuation.finish() }
        var requests: [MediaDownloadRequest] = []
        var tasks: [Task<BatchOutcome?, Never>] = []
        let start: MediaDownloadModel.StartDownloads = { request in
            requests.append(request)
            let retry = requests.count > 1
            let work = request.selections.indices.map { index in
                WorkItem(inputs: []) { context in
                    context.phase(.downloading)
                    if !retry {
                        switch index {
                        case 0: throw EngineError.protectionDiskFull
                        case 2: throw CancellationError()
                        case 3:
                            for await _ in held.stream { break }
                        default: break
                        }
                    }
                    let name = retry ? "retry.txt" : "download-\(index).txt"
                    let staged = try context.stagingURL(for: root, name: name)
                    try Data("downloaded".utf8).write(to: staged)
                    return .created(in: root, outputs: [StagedFile(url: staged, name: name, check: .text(.utf8))])
                }
            }
            let batch = Batch(operation: .folderDownloadMedia, items: work)
            let task = jobs.run(batch: batch)
            tasks.append(task)
            self.addTeardownBlock {
                task.cancel()
                _ = await task.value
            }
            return (batch.id, task)
        }
        model.urls = "https://example.com/playlist"
        model.analyze()
        try await eventually { model.sources.count == 4 }
        model.selectedIDs = Set(model.sources.map(\.id))
        model.download(start)
        let rows = model.downloads
        XCTAssertEqual(rows.count, 4)
        let batchID = try XCTUnwrap(rows.first?.batchID)
        try await eventually {
            jobs.active.first { $0.batchID == batchID }?.completedItems == 3
        }
        let progress = try XCTUnwrap(jobs.active.first { $0.batchID == batchID })
        XCTAssertTrue(model.downloads.allSatisfy { $0.outcome == nil })
        XCTAssertEqual(
            model.status(of: rows[0], progress: progress),
            .failed(UserMessages.describeResult(.protectionDiskFull, file: rows[0].selection.source.title)))
        let output = root.appending(path: "download-1.txt")
        XCTAssertEqual(model.status(of: rows[1], progress: progress), .done([output]))
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.path))
        XCTAssertEqual(model.status(of: rows[2], progress: progress), .cancelled)
        XCTAssertEqual(model.status(of: rows[3], progress: progress), .running(.downloading, fraction: nil))
        model.retry(rows[1].id, progress: progress, start)
        model.retry(rows[2].id, progress: progress, start)
        XCTAssertEqual(requests.count, 1)
        model.retry(rows[0].id, progress: progress, start)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(requests[1].selections, [rows[0].selection])
        XCTAssertNotEqual(model.downloads[0].batchID, batchID)
        XCTAssertEqual(model.status(of: model.downloads[0], progress: progress), .queued)
        try await eventually { model.downloads[0].outcome != nil }
        let retried = root.appending(path: "retry.txt")
        XCTAssertEqual(model.status(of: model.downloads[0], progress: nil), .done([retried]))
        held.continuation.finish()
        for task in tasks { _ = await task.value }
        try await eventually { model.downloads.allSatisfy { $0.outcome != nil } }
        XCTAssertEqual(model.status(of: model.downloads[0], progress: nil), .done([retried]))
        XCTAssertEqual(model.status(of: model.downloads[1], progress: nil), .done([output]))
        XCTAssertEqual(model.status(of: model.downloads[2], progress: nil), .cancelled)
    }

    func testPanelRetryForwardsOriginalIndexInEitherCompletionOrder() async throws {
        for retryFirst in [true, false] {
            let root = try fixtureFolder()
            let model = MediaDownloadModel(destination: root, tools: try fakeTools(in: root, count: 2))
            addTeardownBlock { await model.close() }
            model.urls = "https://example.com/list"
            model.analyze()
            try await eventually { model.sources.count == 2 }
            model.selectedIDs = Set(model.sources.map(\.id))
            let parent = UUID()
            let child = UUID()
            let completed = ItemOutcome.succeeded(outputs: [root], warnings: [])
            let failure = ItemOutcome.failed(.protectionDiskFull)
            func pending(_ id: UUID, outcomes: [ItemOutcome], until gate: AsyncStream<Void>) -> Task<
                BatchOutcome?, Never
            > {
                Task {
                    for await _ in gate { break }
                    return BatchOutcome(
                        batchID: id, operation: .folderDownloadMedia, inputs: outcomes.map { _ in [] },
                        outcomes: outcomes,
                        clipboardText: nil, reportText: nil, record: nil, historyFailed: false,
                        details: outcomes.map { _ in ItemDetails() })
                }
            }
            let original = AsyncStream<Void>.makeStream()
            let retry = AsyncStream<Void>.makeStream()
            defer {
                original.continuation.finish()
                retry.continuation.finish()
            }
            model.download { _ in (parent, pending(parent, outcomes: [completed, failure], until: original.stream)) }
            let failed = model.downloads[1]
            var progress = JobCenter.ActiveBatch(
                id: UUID(), batchID: parent, operation: .folderDownloadMedia, fileNames: ["A", "B"])
            progress.itemOutcomes = [nil, failure]
            model.onRetryFromBatch = { request, parentID, indices in
                XCTAssertEqual(parentID, parent)
                XCTAssertEqual(indices, [1])
                XCTAssertEqual(request.selections, [failed.selection])
                return (child, pending(child, outcomes: [completed], until: retry.stream))
            }
            model.retry(failed.id, progress: progress) { _ in
                XCTFail("Retry lost its parent")
                throw CancellationError()
            }
            XCTAssertEqual(model.downloads[1].batchID, child)
            XCTAssertEqual(model.downloads[1].index, 0)
            if retryFirst {
                retry.continuation.finish()
                try await eventually { model.downloads[1].outcome == completed }
                XCTAssertNil(model.downloads[0].outcome)
                original.continuation.finish()
            } else {
                original.continuation.finish()
                try await eventually { model.downloads[0].outcome == completed }
                XCTAssertNil(model.downloads[1].outcome)
                retry.continuation.finish()
            }
            try await eventually { model.downloads.allSatisfy { $0.outcome == completed } }
            XCTAssertEqual(model.downloads[1].id, failed.id)
        }
    }

    func testReadyLinksCanDownloadWhileOtherLinksWaitAndMoreArrive() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let script = """
            #!/bin/sh
            for argument; do page="$argument"; done
            name=${page##*/}
            echo "$name" >> '\(root.path)/starts'
            case "$name" in
              first|second) while [ ! -f "\(root.path)/$name" ]; do sleep 0.05; done ;;
            esac
            printf '{"id":"%s","title":"%s","webpage_url":"%s"}' "$name" "$name" "$page"
            """
        try Data(script.utf8).write(to: tools.python)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        let starts = root.appending(path: "starts")
        func started() -> [String] {
            (try? String(contentsOf: starts, encoding: .utf8).split(separator: "\n").map(String.init)) ?? []
        }
        let first = "https://example.com/first"
        let second = "https://example.com/second"
        model.urls = [first, second, first].joined(separator: "\n")
        model.analyze()
        let third = try XCTUnwrap(URL(string: "https://example.com/third"))
        model.addDroppedURLs([third, third])
        try await eventually { started().count >= 2 }
        XCTAssertEqual(started().sorted(), ["first", "second"])
        try Data().write(to: root.appending(path: "second"))
        try await eventually { model.sources.count == 2 }
        XCTAssertEqual(model.sources.map(\.title), ["second", "third"])
        XCTAssertTrue(model.isAnalyzing)
        XCTAssertTrue(model.canDownload)
        model.urls = "https://example.com/fourth"
        XCTAssertTrue(model.canAnalyze)
        model.analyze()
        var requests: [MediaDownloadRequest] = []
        let held = AsyncStream<Void>.makeStream()
        defer { held.continuation.finish() }
        model.download { request in
            requests.append(request)
            return (
                UUID(),
                Task {
                    for await _ in held.stream { break }
                    return nil
                }
            )
        }
        XCTAssertEqual(requests.first?.selections.map(\.source.title), ["second", "third"])
        try await eventually { model.sources.first?.title == "fourth" }
        XCTAssertEqual(model.downloads.count, 2)
        XCTAssertTrue(model.downloads.allSatisfy { $0.outcome == nil })
        XCTAssertTrue(model.isAnalyzing)
        try Data().write(to: root.appending(path: "first"))
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(Set(model.selectedSources.map(\.title)), ["first", "fourth"])
        XCTAssertEqual(started().sorted(), ["first", "fourth", "second", "third"])
        model.kind = .audio
        model.addDroppedURLs([third])
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.selectedSources.map(\.title), ["first", "fourth", "third"])
        XCTAssertTrue(model.downloads.allSatisfy { $0.selection.format == .source })
    }

    func testStoppingRestoresUnfinishedLinksAndKeepsEarlierSelections() async throws {
        let root = try fixtureFolder()
        let tools = try fakeTools(in: root)
        let model = MediaDownloadModel(destination: root, tools: tools)
        addTeardownBlock { await model.close() }
        model.urls = "https://example.com/video"
        model.analyze()
        try await eventually { model.canDownload }
        model.resolution = 720
        let script = """
            #!/bin/sh
            for arg; do name=${arg##*/}; done
            if [ "$name" = slow ] && [ ! -e '\(root.path)/released' ]; then sleep 20; fi
            if [ "$name" = missing ]; then echo 'HTTP Error 404' >&2; exit 1; fi
            printf '{"id":"%s","title":"%s","webpage_url":"%s","formats":[{"height":360,"ext":"mp4"}]}' "$name" "$name" "$arg"
            """
        try Data(script.utf8).write(to: tools.python)
        XCTAssertTrue(model.urls.isEmpty)
        model.urls = "https://example.com/slow\nhttps://example.com/missing"
        model.analyze()
        try await eventually { model.failures.count == 1 }
        model.urls = "https://example.com/new"
        model.cancelAnalysis()
        XCTAssertEqual(model.urls, "https://example.com/slow\nhttps://example.com/new")
        XCTAssertTrue(model.canDownload)
        XCTAssertFalse(model.isAnalyzing)
        try Data().write(to: root.appending(path: "released"))
        model.analyze()
        try await eventually { !model.isAnalyzing }
        XCTAssertEqual(model.sources.map(\.title), ["Fixture", "slow", "new"])
        XCTAssertEqual(model.selectedSources.map(\.title), ["Fixture"])
        XCTAssertEqual(model.resolution, 720)
        model.download { _ in (UUID(), Task { nil }) }
        XCTAssertEqual(model.sources.map(\.title), ["slow", "new"])
        XCTAssertEqual(model.failures.count, 1)
        model.clearResults()
        XCTAssertTrue(model.sources.isEmpty && model.failures.isEmpty)
        XCTAssertEqual(model.downloads.count, 1)
    }

    func testSelectionsBeyondTheLimitCannotStartADownload() async throws {
        let root = try fixtureFolder()
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        let listing = """
            #!/bin/sh
            for argument; do page="$argument"; done
            printf '{"entries":['
            i=0
            while [ $i -lt 300 ]; do
              [ $i -gt 0 ] && printf ','
              printf '{"id":"e%s","title":"E","webpage_url":"%s/%s"}' $i "$page" $i
              i=$((i + 1))
            done
            printf ']}'
            """
        for (name, script) in [
            ("python3", listing), ("qjs", "#!/bin/sh\nexit 0\n"), ("ffmpeg", "#!/bin/sh\nexit 0\n"),
            ("ffprobe", "#!/bin/sh\nexit 0\n"),
        ] {
            try Data(script.utf8).write(to: bin.appending(path: name))
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o700], ofItemAtPath: bin.appending(path: name).path)
        }
        let model = MediaDownloadModel(destination: root, tools: try MediaDownloadTools(directory: bin))
        addTeardownBlock { await model.close() }
        model.urls = "https://example.com/a\nhttps://example.com/b"
        model.submitURLs { _ in (UUID(), Task { nil }) }
        try await eventually { model.sources.count == 600 }
        model.selectedIDs = Set(model.sources.map(\.id))
        XCTAssertTrue(model.exceedsSelectionLimit)
        XCTAssertFalse(model.canDownload)
        model.selectedIDs = Set(model.sources.prefix(MediaDownloader.selectionLimit).map(\.id))
        XCTAssertTrue(model.canDownload)
    }

    func testDownloadRowsExplainTheDownloadReason() {
        let row = UserMessages.describeDownloadFailure(
            .decodeFailed("The website refused the request or applied a rate limit"), title: "Clip")
        XCTAssertTrue(row.contains("Clip"))
        XCTAssertFalse(row.contains("decoding failed"))
        XCTAssertNotEqual(row, UserMessages.describeResult(.decodeFailed("x"), file: "Clip"))
    }

    func testActivityNamesTheDownloadAndShowsThePanelReason() {
        let error = EngineError.decodeFailed("The media was not found; it may have been removed")
        let outcome = BatchOutcome(
            batchID: UUID(), operation: .folderDownloadMedia, inputs: [[]],
            outcomes: [.failed(error)], clipboardText: nil, reportText: nil, record: nil, historyFailed: false,
            details: [ItemDetails()])
        let activity = ActivityResult(outcome, fileNames: ["Concert"])
        let expected = UserMessages.describeDownloadFailure(error, title: "Concert")
        XCTAssertEqual(activity.problems.first?.message, expected)
        XCTAssertTrue(activity.details.contains(expected))
        XCTAssertTrue(BatchSummary(outcome, fileNames: ["Concert"]).body.contains(expected))
    }

    private nonisolated static func recognize(_ image: CGImage) throws -> String {
        let recognition = VNRecognizeTextRequest()
        recognition.recognitionLanguages = ["en-US"]
        for (stage, devices) in try recognition.supportedComputeStageDevices {
            for case .cpu(let cpu) in devices {
                recognition.setComputeDevice(.cpu(cpu), for: stage)
                break
            }
        }
        try VNImageRequestHandler(cgImage: image).perform([recognition])
        return (recognition.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: " ")
    }

    func testMP4AndWebMExplainEmbeddedTracksBeforeDownload() async throws {
        if let reason = try await TextRecognitionProbe.unavailableReason(recognize: { try Self.recognize($0) }) {
            throw XCTSkip("Download panel text recognition unavailable: \(reason)")
        }
        let model = MediaDownloadModel(destination: try fixtureFolder())
        addTeardownBlock { await model.close() }
        let frame = NSRect(x: -5000, y: 0, width: 820, height: 640)
        let window = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(
            rootView: MediaDownloadView(
                model: model, close: {},
                start: { _ in throw CancellationError() }, progress: { _ in nil }
            )
            .environment(\.locale, Locale(identifier: "en"))
            .background(Color(nsColor: .windowBackgroundColor)))
        window.contentView = host
        let notice =
            "Only the first video and audio tracks are saved. Activity asks before leaving out extra tracks or embedded subtitles."
        for format in [MediaDownloadFormat.mp4, .mov, .webm, .source] {
            model.format = format
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            let rendered = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rendered)
            let snapshot = XCTAttachment(
                data: try XCTUnwrap(rendered.representation(using: .png, properties: [:])),
                uniformTypeIdentifier: "public.png")
            snapshot.name = "download-panel-" + format.rawValue
            snapshot.lifetime = .keepAlways
            add(snapshot)
            let bitmap = try XCTUnwrap(rendered.cgImage)
            let visible = try Self.recognize(bitmap)
            XCTAssertEqual(visible.contains(notice), format != .source, visible)
        }
    }

    private func fixtureFolder() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "MacEaseDownloadModel-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        return root
    }

    private func distinctTools(in root: URL) throws -> MediaDownloadTools {
        let tools = try fakeTools(in: root)
        let script = """
            #!/bin/sh
            for page; do :; done
            name=${page##*/}
            printf '{"id":"%s","title":"%s","webpage_url":"%s","duration":10}' "$name" "$name" "$page"
            """
        try Data(script.utf8).write(to: tools.python)
        return tools
    }

    private func fakeTools(in root: URL, count: Int = 1) throws -> MediaDownloadTools {
        let bin = root.appending(path: "bin", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: false)
        var metadata =
            #"{"id":"fixture","title":"Fixture","webpage_url":"https://example.com/video","duration":10,"formats":[{"height":720,"ext":"mp4"}],"subtitles":{"ja":[{"ext":"vtt"}]}}"#
        if count > 1 {
            let entries = (0..<count).map {
                metadata.replacingOccurrences(of: "fixture", with: "fixture-\($0)")
                    .replacingOccurrences(of: "https://example.com/video", with: "https://example.com/video-\($0)")
            }
            metadata = #"{"_type":"playlist","entries":["# + entries.joined(separator: ",") + "]}"
        }
        let scripts = [
            "python3": "#!/bin/sh\nprintf '%s' '\(metadata)'\n",
            "qjs": "#!/bin/sh\nexit 0\n", "ffmpeg": "#!/bin/sh\nexit 0\n", "ffprobe": "#!/bin/sh\nexit 0\n",
        ]
        for (name, script) in scripts {
            let url = bin.appending(path: name)
            try Data(script.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        return try MediaDownloadTools(directory: bin)
    }

    private func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(condition(), "Timed out waiting for the download window")
    }
}
