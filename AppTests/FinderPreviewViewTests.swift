import AppKit
import Engine
import PDFKit
import SwiftUI
import XCTest

@testable import MacEase

@MainActor
final class FinderPreviewViewTests: XCTestCase {
    private let first = URL(fileURLWithPath: "/tmp/first.png")
    private let second = URL(fileURLWithPath: "/tmp/second.txt")
    private let trust = PreviewTrust(level: .standard, resolvedPath: "/tmp/first.png")

    func testPreviousContentStaysUntilTheNextFileIsReady() {
        let state = FinderPreviewState()
        state.urls = [first, second]
        state.generation = 1
        state.trust = trust
        state.kind = .image
        XCTAssertEqual(state.shown?.url, first)
        XCTAssertFalse(state.isLoading)

        state.generation = 2
        state.selectedIndex = 1
        state.kind = nil
        state.trust = nil
        XCTAssertTrue(state.isLoading)
        XCTAssertEqual(state.shown?.url, first)
        XCTAssertEqual(state.shown?.generation, 1)

        state.trust = trust
        XCTAssertEqual(state.shown?.url, first, "trust alone is not enough to show the next file")
        state.kind = .text
        XCTAssertEqual(state.shown?.url, second)
        XCTAssertEqual(state.shown?.kind, .text)
        XCTAssertEqual(state.shown?.generation, 2)
    }

    func testHeaderActionsTargetOnlyTheFileWhoseContentIsShown() {
        let state = FinderPreviewState()
        state.urls = [first, second]
        state.generation = 1
        state.trust = trust
        state.kind = .image
        XCTAssertEqual(state.actionURL, first)

        state.generation = 2
        state.selectedIndex = 1
        state.kind = nil
        state.trust = nil
        XCTAssertEqual(state.selectedURL, second, "the header names the file being loaded")
        XCTAssertEqual(state.shown?.url, first)
        XCTAssertNil(state.actionURL, "its buttons wait while the first file's content still shows")

        state.trust = trust
        state.kind = .text
        XCTAssertEqual(state.actionURL, second)
        XCTAssertEqual(state.actionURL, state.shown?.url)
        state.fileFailure = "This file could not be read."
        XCTAssertEqual(state.actionURL, second, "a file that failed to preview can still be opened")
    }

    func testClearingOrFailingDropsThePreviousContent() {
        let state = FinderPreviewState()
        state.urls = [first]
        state.trust = trust
        state.kind = .image
        state.fileFailure = "This file could not be read."
        XCTAssertNil(state.shown)
        XCTAssertFalse(state.isLoading)

        state.fileFailure = nil
        state.kind = .image
        XCTAssertEqual(state.shown?.url, first)
        state.urls = []
        XCTAssertNil(state.shown)
    }

    func testCommandOptionArrowsStepThroughTheSelection() async throws {
        let state = FinderPreviewState()
        state.urls = [first, second, URL(fileURLWithPath: "/tmp/third.md")]
        state.selectedIndex = 1
        var selected: [Int] = []
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        let staging = StagingArea(
            supportDirectory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 420, height: 400), styleMask: [.borderless], backing: .buffered,
            defer: false)
        var mounted = false
        let host = NSHostingView(
            rootView: FinderPreviewView(
                state: state, settings: settings, staging: staging, close: {}, retry: {},
                select: { selected.append($0) },
                resize: { _ in }, tuck: { _ in }
            ).onAppear { mounted = true })
        window.contentView = host
        window.level = .belowDesktop
        window.orderFrontRegardless()
        defer { window.orderOut(nil) }
        try await waitUntil {
            window.layoutIfNeeded()
            return mounted && host.fittingSize.width > 0
        }
        window.displayIfNeeded()

        XCTAssertFalse(window.performKeyEquivalent(with: try arrow(right: true, modifiers: .option)))
        XCTAssertEqual(selected, [], "Option-Arrow stays with text navigation")
        XCTAssertTrue(window.performKeyEquivalent(with: try arrow(right: true, modifiers: [.command, .option])))
        XCTAssertTrue(window.performKeyEquivalent(with: try arrow(right: false, modifiers: [.command, .option])))
        XCTAssertEqual(selected, [2, 0])
    }

    func testSelectionShortcutLeavesTextFieldsTextViewsAndSelectionsAlone() async throws {
        let state = FinderPreviewState()
        state.urls = [first, second, URL(fileURLWithPath: "/tmp/third.md")]
        state.selectedIndex = 1
        var selected: [Int] = []
        let field = NSTextField(string: "search")
        field.frame = NSRect(x: 0, y: 0, width: 100, height: 22)
        let textView = NSTextView(frame: NSRect(x: 0, y: 30, width: 100, height: 40))
        textView.string = "selectable text"
        textView.isEditable = false
        textView.setSelectedRange(NSRange(location: 0, length: 4))
        let selectionHolder = CopyableSelectionView(frame: NSRect(x: 0, y: 80, width: 40, height: 40))
        let (window, host) = try await hostPanel(state, responders: [field, textView, selectionHolder]) {
            selected.append($0)
        }
        defer { window.orderOut(nil) }
        let next = try arrow(right: true, modifiers: [.command, .option])

        for responder in [field, textView, selectionHolder] as [NSView] {
            XCTAssertTrue(window.makeFirstResponder(responder))
            XCTAssertFalse(window.performKeyEquivalent(with: next), "\(type(of: responder)) keeps the arrows")
        }
        XCTAssertEqual(selected, [])

        selectionHolder.hasSelection = false
        XCTAssertTrue(window.makeFirstResponder(selectionHolder))
        XCTAssertTrue(window.performKeyEquivalent(with: next))
        XCTAssertTrue(window.makeFirstResponder(host))
        XCTAssertTrue(window.performKeyEquivalent(with: next))
        XCTAssertEqual(selected, [2, 2])
    }

    func testSpaceStaysWithAFocusedControlUnderFullKeyboardAccess() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered,
            defer: false)
        let control = NSButton(title: "Info", target: nil, action: nil)
        XCTAssertFalse(
            PreviewPanelShortcut.playPause.isAvailable(firstResponder: control, in: window, fullKeyboardAccess: true))
        XCTAssertTrue(
            PreviewPanelShortcut.playPause.isAvailable(firstResponder: control, in: window, fullKeyboardAccess: false))
        XCTAssertTrue(
            PreviewPanelShortcut.playPause.isAvailable(firstResponder: window, in: window, fullKeyboardAccess: true))
        XCTAssertTrue(
            PreviewPanelShortcut.nextFile.isAvailable(firstResponder: control, in: window, fullKeyboardAccess: true))
        XCTAssertFalse(
            PreviewPanelShortcut.playPause.isAvailable(
                firstResponder: NSTextView(), in: window, fullKeyboardAccess: false))
    }

    func testSpaceDoesNothingInADisabledViewer() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 100, height: 100), styleMask: [.borderless],
            backing: .buffered, defer: false)
        defer { window.orderOut(nil) }
        var presses = 0
        let host = NSHostingView(rootView: SpaceProbe(disabled: false) { presses += 1 })
        window.contentView = host
        window.level = .belowDesktop
        window.orderFrontRegardless()
        let space = try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false, keyCode: 49))
        try await waitUntil {
            window.layoutIfNeeded()
            return window.performKeyEquivalent(with: space)
        }
        XCTAssertEqual(presses, 1)

        host.rootView = SpaceProbe(disabled: true) { presses += 1 }
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertFalse(window.performKeyEquivalent(with: space))
        XCTAssertEqual(presses, 1)
    }

    func testLoadingIndicatorBelongsToTheGenerationThatWaited() {
        let state = FinderPreviewState()
        state.urls = [first, second]
        state.generation = 1
        state.trust = trust
        state.kind = .image
        state.revealLoadingIndicator(for: 1)
        XCTAssertFalse(state.showsLoadingIndicator, "a loaded file never shows the spinner")

        state.generation = 2
        state.selectedIndex = 1
        state.kind = nil
        state.trust = nil
        XCTAssertFalse(state.showsLoadingIndicator, "no spinner on the first frame of the next file")
        state.revealLoadingIndicator(for: 1)
        XCTAssertFalse(state.showsLoadingIndicator, "a stale delay cannot reveal it")
        state.revealLoadingIndicator(for: 2)
        XCTAssertTrue(state.showsLoadingIndicator)

        state.trust = trust
        state.kind = .text
        XCTAssertFalse(state.showsLoadingIndicator)
    }

    func testAnnouncementUsesTheRealKind() throws {
        let directory = try PreviewImageFixtures.directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = directory.appending(path: "notes.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        let folderKind = try XCTUnwrap(
            try directory.resourceValues(forKeys: [.localizedTypeDescriptionKey]).localizedTypeDescription)
        let spoken = try FinderPreviewView.spokenDescription(of: folder)
        XCTAssertTrue(spoken.hasPrefix("notes.md"))
        XCTAssertTrue(spoken.hasSuffix(folderKind), spoken)
    }

    func testPreviousFileStopsTakingClicksWhileTheNextFileLoads() async throws {
        let directory = try PreviewFixtures.directory(self)
        let note = directory.appendingPathComponent("note.txt")
        try Data("hello".utf8).write(to: note)
        let state = FinderPreviewState()
        state.urls = [note, second]
        state.generation = 1
        state.trust = PreviewTrust(level: .standard, resolvedPath: note.path)
        state.kind = .text
        let (window, host) = try await hostPanel(state) { _ in }
        defer { window.orderOut(nil) }
        let point = host.convert(NSPoint(x: host.bounds.midX, y: host.bounds.height * 0.25), to: host.superview)
        try await waitUntil { Self.isInScrollView(host.hitTest(point)) }

        state.generation = 2
        state.selectedIndex = 1
        state.kind = nil
        state.trust = nil
        try await waitUntil {
            window.layoutIfNeeded()
            return !Self.isInScrollView(host.hitTest(point))
        }
    }

    func testDividerAndGripStayOnPhysicalSidesInEitherLayoutDirection() async throws {
        let cases: [(FinderPreviewGeometry.Dock, Bool, LayoutDirection)] = [
            (.left, true, .rightToLeft), (.right, false, .rightToLeft), (.left, true, .leftToRight),
            (.right, false, .leftToRight), (.inset, true, .leftToRight), (.inset, true, .rightToLeft),
        ]
        for (dock, gripOnLeft, direction) in cases {
            let state = FinderPreviewState()
            state.dock = dock
            let (window, host) = try await hostPanel(state, layoutDirection: direction) { _ in }
            defer { window.orderOut(nil) }
            let grip = try XCTUnwrap(Self.descendant(of: host) { $0 is PreviewResizeEdge.ResizeView })
            let edge = try XCTUnwrap(grip as? PreviewResizeEdge.ResizeView)
            XCTAssertEqual(edge.left, gripOnLeft)
            let frame = grip.convert(grip.bounds, to: host)
            XCTAssertEqual(
                gripOnLeft ? frame.minX : host.bounds.maxX - frame.maxX, 0, accuracy: 0.5, "\(dock) \(direction)")
            let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: bitmap)
            func brightness(_ x: Int) throws -> CGFloat {
                let color = try XCTUnwrap(bitmap.colorAt(x: x, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
                return color.brightnessComponent
            }
            let (left, right) = (try brightness(0), try brightness(bitmap.pixelsWide - 1))
            // The separator darkens the edge facing Finder.
            XCTAssertNotEqual(left, right, accuracy: 0.01, "\(dock) \(direction)")
            XCTAssertEqual(left > right, gripOnLeft, "\(dock) \(direction) divider is on the wrong edge")
        }
    }

    func testReducedTransparencyRoundsOnlyTheOuterCornersAndContrastStrengthensTheRim() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for dock in [FinderPreviewGeometry.Dock.right, .left, .inset] {
                func render(_ contrast: ColorSchemeContrast) throws -> NSBitmapImageRep {
                    let view = Color.clear.frame(width: 28, height: 72)
                        .modifier(FinderPreviewSurface(dock: dock, reduceTransparency: true, contrast: contrast))
                        .environment(\.layoutDirection, direction)
                        .environment(\.colorScheme, .light)
                        .environment(\.displayScale, 2)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    return NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                }
                let standard = try render(.standard)
                let increased = try render(.increased)
                let seam = dock == .right ? 0 : standard.pixelsWide - 1
                let outer = standard.pixelsWide - 1 - seam
                for bitmap in [standard, increased] {
                    for y in [1, bitmap.pixelsHigh - 2] {
                        XCTAssertEqual(bitmap.colorAt(x: seam, y: y)?.alphaComponent, 1)
                        XCTAssertEqual(bitmap.colorAt(x: outer, y: y)?.alphaComponent, 0)
                    }
                    XCTAssertEqual(bitmap.colorAt(x: 28, y: 72)?.alphaComponent, 1)
                }
                func brightness(_ bitmap: NSBitmapImageRep, _ x: Int) throws -> CGFloat {
                    try XCTUnwrap(bitmap.colorAt(x: x, y: 72)?.usingColorSpace(.deviceRGB)).brightnessComponent
                }
                XCTAssertLessThan(try brightness(increased, outer), try brightness(standard, outer))
                XCTAssertLessThan(try brightness(increased, seam), try brightness(standard, seam))
                let inside = seam == 0 ? 1 : seam - 1
                XCTAssertEqual(try brightness(increased, inside), try brightness(increased, 28), accuracy: 0.01)
            }
        }
    }

    func testLockedAndUnreadablePDFsKeepThePlaceholderReadingSurface() async throws {
        let directory = try PreviewFixtures.directory(self)
        let source = try PreviewFindTests.pdf(pages: ["page"], in: directory)
        let locked = directory.appending(path: "locked.pdf")
        let broken = directory.appending(path: "broken.pdf")
        let document = try XCTUnwrap(PDFDocument(url: source))
        XCTAssertTrue(
            document.write(to: locked, withOptions: [.userPasswordOption: "test", .ownerPasswordOption: "owner"]))
        try Data("invalid".utf8).write(to: broken)
        try await PreviewFixtures.withAccessibilityEnabled {
            let state = FinderPreviewState()
            let (window, host) = try await hostPanel(state) { _ in }
            defer { window.orderOut(nil) }
            @MainActor func bodyColor() throws -> NSColor {
                window.layoutIfNeeded()
                window.displayIfNeeded()
                let bitmap = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: bitmap)
                return try XCTUnwrap(bitmap.colorAt(x: 24, y: bitmap.pixelsHigh / 2)?.usingColorSpace(.deviceRGB))
            }
            let placeholder = try bodyColor()
            XCTAssertGreaterThan(placeholder.alphaComponent, 0.8)
            for url in [locked, broken] {
                state.generation += 1
                state.urls = [url]
                state.trust = PreviewTrust(level: .standard, resolvedPath: url.path)
                state.kind = .pdf
                try await waitUntil {
                    if url == locked { return Self.descendant(of: host) { $0 is NSSecureTextField } != nil }
                    return PreviewFixtures.visibleTexts(in: host).contains("This preview could not be displayed.")
                }
                let color = try bodyColor()
                XCTAssertEqual(color.alphaComponent, placeholder.alphaComponent, accuracy: 0.02)
                XCTAssertEqual(color.brightnessComponent, placeholder.brightnessComponent, accuracy: 0.03)
            }
        }
    }

    func testChevronPointsTowardFinderForCollapseAndAwayForExpand() throws {
        for direction in [LayoutDirection.leftToRight, .rightToLeft] {
            for dock in [FinderPreviewGeometry.Dock.right, .left, .inset] {
                for expanding in [false, true] {
                    let symbol = dock.chevron(expanding: expanding)
                    let expectedLeft = dock == .right ? !expanding : expanding
                    let image = Image(systemName: symbol).font(.system(size: 32))
                        .frame(width: 48, height: 48).environment(\.layoutDirection, direction)
                    let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(ImageRenderer(content: image).cgImage))
                    let center = (0..<bitmap.pixelsWide).filter {
                        (bitmap.colorAt(x: $0, y: bitmap.pixelsHigh / 2)?.alphaComponent ?? 0) > 0.5
                    }
                    let tip = try XCTUnwrap(center.first)
                    XCTAssertEqual(tip < bitmap.pixelsWide / 2, expectedLeft, "\(dock) \(direction) \(expanding)")
                }
            }
        }
    }

    private static func descendant(of view: NSView, where matches: (NSView) -> Bool) -> NSView? {
        for subview in view.subviews {
            if matches(subview) { return subview }
            if let found = descendant(of: subview, where: matches) { return found }
        }
        return nil
    }

    private static func isInScrollView(_ view: NSView?) -> Bool {
        var current = view
        while let view = current {
            if view is NSScrollView { return true }
            current = view.superview
        }
        return false
    }

    private func hostPanel(
        _ state: FinderPreviewState, layoutDirection: LayoutDirection = .leftToRight, responders: [NSView] = [],
        select: @escaping (Int) -> Void
    ) async throws -> (NSWindow, NSHostingView<some View>) {
        let settings = SettingsStore(defaults: try makeIsolatedDefaults())
        let staging = StagingArea(
            supportDirectory: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        let window = NSWindow(
            contentRect: NSRect(x: -5_000, y: 0, width: 420, height: 400), styleMask: [.borderless], backing: .buffered,
            defer: false)
        var mounted = false
        let host = NSHostingView(
            rootView: FinderPreviewView(
                state: state, settings: settings, staging: staging, close: {}, retry: {}, select: select,
                resize: { _ in }, tuck: { _ in }
            )
            .environment(\.layoutDirection, layoutDirection)
            .overlay { if !responders.isEmpty { TestResponders(views: responders) } }
            .onAppear { mounted = true })
        window.contentView = host
        window.level = .belowDesktop
        window.orderFrontRegardless()
        try await waitUntil {
            window.layoutIfNeeded()
            return mounted && host.fittingSize.width > 0
        }
        window.displayIfNeeded()
        return (window, host)
    }

    private func waitUntil(timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + timeout
        while !condition() {
            guard ContinuousClock.now < deadline else {
                XCTFail("condition not met in time")
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func arrow(right: Bool, modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        let scalar = try XCTUnwrap(UnicodeScalar(right ? NSRightArrowFunctionKey : NSLeftArrowFunctionKey))
        let key = String(Character(scalar))
        return try XCTUnwrap(
            NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers.union([.function, .numericPad]),
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil, characters: key,
                charactersIgnoringModifiers: key, isARepeat: false, keyCode: right ? 124 : 123))
    }
}

private final class CopyableSelectionView: NSView, NSMenuItemValidation {
    var hasSelection = true

    override var acceptsFirstResponder: Bool { true }

    @objc func copy(_ sender: Any?) {}

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        menuItem.action == #selector(copy(_:)) && hasSelection
    }
}

private struct SpaceProbe: View {
    let disabled: Bool
    let pressed: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 100, height: 100)
            .previewShortcut(.playPause) {
                pressed()
                return true
            }
            .disabled(disabled)
    }
}
