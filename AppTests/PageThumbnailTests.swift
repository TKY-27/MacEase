import PDFKit
import XCTest

@testable import MacEase

@MainActor
final class PageThumbnailTests: XCTestCase {
    func testThumbnailsAcrossDocumentGenerations() async throws {
        let root = try PreviewImageFixtures.directory()
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "pages.pdf")
        let count = 96
        try writePages(to: url, count: count, shadeOffset: 0)
        for _ in 0..<5 {
            let start = ContinuousClock.now
            let entries = try await PageEntry.entries(for: [url], splitsPages: true)
            var last: CGImage?
            for entry in entries {
                last = await entry.source.load(pageIndex: entry.pageIndex)
                XCTAssertNotNil(last)
            }
            let seconds = (ContinuousClock.now - start) / .seconds(1)
            print("pdf.scroll seconds=\(seconds)")
            XCTAssertEqual(entries.count, count)
        }

        let entries = try await PageEntry.entries(for: [url], splitsPages: true)
        var originalPixels: [Int: Data] = [:]
        for offset in [0, 19] {
            if offset > 0 {
                let replacement = root.appending(path: "replacement.pdf")
                try writePages(to: replacement, count: count, shadeOffset: offset)
                let changed = expectation(description: "Visible thumbnails invalidate")
                withObservationTracking {
                    _ = entries[0].source.generation.revision
                } onChange: {
                    changed.fulfill()
                }
                _ = try FileManager.default.replaceItemAt(url, withItemAt: replacement)
                await fulfillment(of: [changed], timeout: 3)
            }
            for index in stride(from: 0, to: count, by: 7) {
                let rendered = await entries[index].source.load(pageIndex: entries[index].pageIndex)
                let document = try XCTUnwrap(PDFDocument(url: url))
                let reference = try withExtendedLifetime(document) {
                    let page = try XCTUnwrap(document.page(at: index))
                    let expected = page.thumbnail(of: CGSize(width: 160, height: 160), for: .cropBox)
                    return try XCTUnwrap(expected.cgImage(forProposedRect: nil, context: nil, hints: nil))
                }
                let actual = try XCTUnwrap(rendered)
                XCTAssertEqual(actual.width, reference.width)
                XCTAssertEqual(actual.height, reference.height)
                let pixels = try XCTUnwrap(actual.dataProvider?.data as Data?)
                XCTAssertEqual(pixels, try XCTUnwrap(reference.dataProvider?.data as Data?))
                if offset == 0 {
                    originalPixels[index] = pixels
                } else {
                    XCTAssertNotEqual(pixels, originalPixels[index])
                }
            }
        }
    }

    func testClosingPanelReleasesDocumentSource() async throws {
        let root = try PreviewImageFixtures.directory()
        addTeardownBlock { try FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "close.pdf")
        try writePages(to: url, count: 2, shadeOffset: 0)
        let host = PanelHost()
        let title = UUID().uuidString
        weak var source: PageThumbnail?
        do {
            let entries = try await PageEntry.entries(for: [url], splitsPages: true)
            source = try XCTUnwrap(entries.first).source
            host.show(title: title) { close in
                PageOrderPanel(actionTitle: "Merge", pages: entries, cancel: close) { _ in close() }
            }
        }
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == title })
        XCTAssertNotNil(source)
        window.close()
        let deadline = ContinuousClock.now + .seconds(3)
        while source != nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(source)
    }

    private func writePages(to url: URL, count: Int, shadeOffset: Int) throws {
        var bounds = CGRect(x: 0, y: 0, width: 240, height: 320)
        let context = try XCTUnwrap(CGContext(url as CFURL, mediaBox: &bounds, nil))
        for index in 0..<count {
            context.beginPDFPage(nil)
            context.setFillColor(gray: CGFloat((index + shadeOffset) % count) / CGFloat(count), alpha: 1)
            context.fill(bounds.insetBy(dx: CGFloat(index % 13), dy: CGFloat(index % 9)))
            context.endPDFPage()
        }
        context.closePDF()
    }
}
