import Engine
import ImageIO
import PDFKit
import SwiftUI
import os

/// `pageIndex` is zero-based; images have none.
struct PageEntry: Identifiable, Sendable {
    let id = UUID()
    let source: PageThumbnail
    var file: URL { source.file }
    let pageIndex: Int?

    static func entries(for files: [URL], splitsPages: Bool) async throws -> [PageEntry] {
        var entries: [PageEntry] = []
        var sources: [URL: PageThumbnail] = [:]
        for file in files {
            let source = sources[file] ?? PageThumbnail(file: file)
            sources[file] = source
            if splitsPages {
                let count = try await source.pageCount()
                entries += (0..<count).map { PageEntry(source: source, pageIndex: $0) }
            } else {
                entries.append(PageEntry(source: source, pageIndex: nil))
            }
        }
        return entries
    }

    var title: String {
        guard let pageIndex else { return file.lastPathComponent }
        return String(localized: "\(file.lastPathComponent), page \(pageIndex + 1)", comment: "Page order row")
    }
}

private struct PageDocumentStamp: Equatable {
    let fileStamp: FileStamp
    let changeSeconds: Int
    let changeNanoseconds: Int

    init(_ file: URL) throws {
        var status = stat()
        guard stat(file.path, &status) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard status.st_mode & S_IFMT == S_IFREG else { throw EngineError.invalidInput(.unsupportedFileType) }
        fileStamp = FileStamp(fileStatus: status, includingIdentity: true)
        changeSeconds = status.st_ctimespec.tv_sec
        changeNanoseconds = status.st_ctimespec.tv_nsec
    }
}

@MainActor
@Observable
final class PageThumbnailGeneration {
    private(set) var revision = 0
    @ObservationIgnored private var fileWatcher: FileChangeWatcher?
    @ObservationIgnored private var directoryWatcher: FileChangeWatcher?
    @ObservationIgnored private var stamp: PageDocumentStamp?

    nonisolated init() {}

    func observe(_ file: URL) throws {
        guard directoryWatcher == nil else { return }
        let observed = revision
        let changed: @MainActor @Sendable () -> Void = { [weak self] in
            guard let self, revision == observed else { return }
            do {
                let current = try PageDocumentStamp(file)
                guard current != stamp else { return }
            } catch let error as POSIXError where error.code == .ENOENT {
                guard stamp != nil else { return }
            } catch {
                Logger(category: "panels").error(
                    "PDF generation check failed: \(error.localizedDescription, privacy: .private)")
            }
            fileWatcher = nil
            directoryWatcher = nil
            stamp = nil
            revision += 1
        }
        // Replacements can leave the old vnode intact.
        directoryWatcher = try FileChangeWatcher(
            root: file.deletingLastPathComponent().resolvingSymlinksInPath(), changed: changed)
        do {
            fileWatcher = try FileChangeWatcher(root: file.resolvingSymlinksInPath(), changed: changed)
            stamp = try PageDocumentStamp(file)
        } catch let error as POSIXError where error.code == .ENOENT {
            // The directory observes its return.
            stamp = nil
        }
    }
}

actor PageThumbnail {
    nonisolated let generation = PageThumbnailGeneration()
    let file: URL
    private var cached: (stamp: PageDocumentStamp, document: PDFDocument)?

    init(file: URL) { self.file = file }

    func pageCount() throws -> Int { try document().pageCount }

    private func document() throws -> PDFDocument {
        let stamp = try PageDocumentStamp(file)
        if let cached, cached.stamp == stamp { return cached.document }
        cached = nil
        guard let document = PDFDocument(url: file) else { throw EngineError.decodeFailed("PDF does not open") }
        cached = (stamp, document)
        return document
    }

    private static let maxPixelEdge = 160

    func load(pageIndex: Int?) async -> CGImage? {
        do {
            try Task.checkCancellation()
            if pageIndex != nil { try await generation.observe(file) }
            try Task.checkCancellation()
            return try render(pageIndex: pageIndex)
        } catch is CancellationError {
            return nil
        } catch {
            let failure = error as NSError
            Logger(category: "panels").error(
                "Thumbnail failed (\(failure.domain, privacy: .public) \(failure.code, privacy: .public)): \(failure.localizedDescription, privacy: .private)"
            )
            return nil
        }
    }

    private func render(pageIndex: Int?) throws -> CGImage {
        if let pageIndex {
            let edge = CGFloat(Self.maxPixelEdge)
            let current = try document()
            guard let page = current.page(at: pageIndex),
                let image = page.thumbnail(of: CGSize(width: edge, height: edge), for: .cropBox)
                    .cgImage(forProposedRect: nil, context: nil, hints: nil)
            else { throw EngineError.decodeFailed("PDF page does not render") }
            guard try document() === current else { throw EngineError.decodeFailed("PDF changed during rendering") }
            return image
        }
        try OperationPlanner.validateInput(file)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: Self.maxPixelEdge,
        ]
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil),
            let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { throw EngineError.decodeFailed("image does not decode") }
        return image
    }
}

struct Thumbnail: View {
    let entry: PageEntry
    var edge = PanelLayout.thumbnailEdge
    @State private var rendered: (revision: Int, image: CGImage)?

    var body: some View {
        let revision = entry.source.generation.revision
        Group {
            if let rendered, rendered.revision == revision {
                Image(decorative: rendered.image, scale: 1)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .overlay { Rectangle().strokeBorder(.separator) }
            } else {
                Rectangle().fill(.quaternary)
            }
        }
        .frame(width: edge, height: edge)
        .task(id: revision) {
            let image = await entry.source.load(pageIndex: entry.pageIndex)
            if !Task.isCancelled { rendered = image.map { (revision, $0) } }
        }
    }
}

/// Drag to reorder; Delete removes.
struct PageOrderPanel: View {
    let actionTitle: String
    @State var pages: [PageEntry]
    let cancel: () -> Void
    let run: ([PageEntry]) -> Void

    @State private var selection = Set<PageEntry.ID>()

    var body: some View {
        VStack(spacing: 0) {
            Text("Drag to change the order. Press Delete to remove pages.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
            List(selection: $selection) {
                ForEach(pages) { page in
                    HStack(spacing: PanelLayout.rowSpacing) {
                        Thumbnail(entry: page)
                        Text(page.title)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .accessibilityElement(children: .combine)
                    .accessibilityAction(named: Text("Move Up")) { move(page, by: -1) }
                    .accessibilityAction(named: Text("Move Down")) { move(page, by: 1) }
                    .contextMenu {
                        Button("Move Up") { move(page, by: -1) }
                        Button("Move Down") { move(page, by: 1) }
                        Button("Remove", role: .destructive) { remove([page.id]) }
                    }
                }
                .onMove { pages.move(fromOffsets: $0, toOffset: $1) }
            }
            .onDeleteCommand { remove(selection) }
            .frame(height: PanelLayout.listHeight)
            PanelBar(actionTitle: actionTitle, canRun: !pages.isEmpty, cancel: cancel) { run(pages) }
        }
        .frame(width: PanelLayout.width)
    }

    private func move(_ page: PageEntry, by offset: Int) {
        guard let index = pages.firstIndex(where: { $0.id == page.id }), pages.indices.contains(index + offset) else {
            return
        }
        pages.swapAt(index, index + offset)
    }

    private func remove(_ ids: Set<PageEntry.ID>) {
        pages.removeAll { ids.contains($0.id) }
        selection.subtract(ids)
    }
}

/// Field and thumbnails stay in sync.
struct PageSelectPanel: View {
    let pages: [PageEntry]
    let cancel: () -> Void
    let run: (IndexSet) -> Void

    @State private var rangeText = ""

    private static let columns = [GridItem(.adaptive(minimum: PanelLayout.thumbnailEdge * 2))]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("Pages", text: $rangeText, prompt: Text(verbatim: "1-3, 5"))
                if PageRanges.parse(rangeText, pageCount: pages.count) == nil {
                    Text("Enter page numbers between 1 and \(pages.count), such as 1-3, 5.")
                        .foregroundStyle(.red)
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVGrid(columns: Self.columns, spacing: PanelLayout.rowSpacing) {
                    ForEach(pages.indices, id: \.self) { index in
                        PageToggle(entry: pages[index], isOn: selected.contains(index)) { toggle(index) }
                    }
                }
                .padding()
            }
            .frame(height: PanelLayout.listHeight)
            PanelBar(
                actionTitle: String(localized: "Extract", comment: "Page select action"), canRun: !selected.isEmpty,
                cancel: cancel
            ) {
                if !selected.isEmpty { run(selected) }
            }
        }
        .frame(width: PanelLayout.wideWidth)
    }

    private var selected: IndexSet {
        PageRanges.parse(rangeText, pageCount: pages.count) ?? IndexSet()
    }

    private func toggle(_ index: Int) {
        var selected = selected
        if selected.contains(index) { selected.remove(index) } else { selected.insert(index) }
        rangeText = PageRanges.format(selected)
    }
}

private struct PageToggle: View {
    let entry: PageEntry
    let isOn: Bool
    let toggle: () -> Void

    private static let selectionWidth: CGFloat = 3

    var body: some View {
        Button(action: toggle) {
            VStack {
                Thumbnail(entry: entry, edge: PanelLayout.thumbnailEdge * 2)
                    .overlay {
                        if isOn { Rectangle().strokeBorder(.tint, lineWidth: Self.selectionWidth) }
                    }
                Text((entry.pageIndex ?? 0) + 1, format: .number)
                    .font(.caption)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text("Page \((entry.pageIndex ?? 0) + 1)"))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// One-based ranges such as `1-3, 5, 8-`.
enum PageRanges {
    /// `nil` when any part is invalid.
    static func parse(_ text: String, pageCount: Int) -> IndexSet? {
        var pages = IndexSet()
        for part in text.split(separator: ",") {
            let bounds = part.split(separator: "-", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard (1...2).contains(bounds.count) else { return nil }
            let first = bounds[0].isEmpty && bounds.count == 2 ? 1 : Int(bounds[0])
            let last = bounds.count == 1 ? first : (bounds[1].isEmpty ? pageCount : Int(bounds[1]))
            guard let first, let last, 1 <= first, first <= last, last <= pageCount else { return nil }
            pages.insert(integersIn: (first - 1)..<last)
        }
        return pages
    }

    static func format(_ pages: IndexSet) -> String {
        pages.rangeView.map { range in
            range.count == 1 ? "\(range.lowerBound + 1)" : "\(range.lowerBound + 1)-\(range.upperBound)"
        }.joined(separator: ", ")
    }
}
