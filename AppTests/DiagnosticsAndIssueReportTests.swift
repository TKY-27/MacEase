import AppKit
import MenuCatalog
import SwiftUI
import Testing

@testable import Engine
@testable import MacEase

@MainActor
@Suite(.serialized)
struct DiagnosticsAndIssueReportTests {
    private let environment = IssueEnvironmentSummary(
        appVersion: "1.2.0 (42)", macOSVersion: "26.1.0", architecture: "arm64", finderExtensionEnabled: true,
        installedInApplications: true, isTranslocated: false, accessibilityTrusted: false,
        bundledToolsReady: true, historyHealthy: true)

    @Test func payloadsNeverReachEitherOutput() throws {
        let token = String(repeating: "deadbeef", count: 8)
        let secrets = [
            "/Users/alice/Desktop/給与明細_2026.pdf", "https://private.example.com/video?token=abcdef0123456789",
            "alice", "給与明細", "private.example.com", "abcdef0123456789", token, "archive-password",
        ]
        let first = secrets.joined(separator: " ")
        let second = "/Volumes/Bob/Taxes.mov https://another.example/secret?password=hidden"
        for (left, right) in [
            (EngineError.decodeFailed(first), EngineError.decodeFailed(second)),
            (.invalidInput(.malformed(first)), .invalidInput(.malformed(second))),
            (.invalidInput(.unsafeArchivePath(first)), .invalidInput(.unsafeArchivePath(second))),
            (.commitFailed(first), .commitFailed(second)),
        ] {
            let contexts = [left, right].map { IssueFailureContext(error: $0, operation: .folderDownloadMedia) }
            #expect(contexts[0] == contexts[1])
            for include in [false, true] {
                let drafts = contexts.map {
                    IssueReportDraft(
                        area: $0.area, operation: $0.operation, category: $0.category,
                        includesEnvironment: include, environment: environment)
                }
                let reports = drafts.map { $0.formattedReport() }
                let urls = try drafts.map { draft in try #require(draft.gitHubIssueURL()).absoluteString }
                #expect(reports[0].utf8.elementsEqual(reports[1].utf8))
                #expect(urls[0].utf8.elementsEqual(urls[1].utf8))
                let decoded = try #require(urls[0].removingPercentEncoding)
                for secret in secrets + ["Bob", "Taxes.mov", "another.example", "hidden"] {
                    #expect(!reports[0].contains(secret))
                    #expect(!urls[0].contains(secret))
                    #expect(!decoded.contains(secret))
                }
            }
        }
    }

    @Test func onlyOptedInFieldsReachTheBugTemplate() throws {
        var draft = IssueReportDraft(
            area: .videoAndAudio, operation: .videoConvert, category: .diskFull, environment: environment)
        #expect(!draft.includesEnvironment)
        let url = try #require(draft.gitHubIssueURL())
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.scheme == "https")
        #expect(parts.host == "github.com")
        #expect(parts.path == "/TKY-27/MacEase/issues/new")
        #expect(parts.user == nil && parts.password == nil && parts.port == nil && parts.fragment == nil)
        let fields = try #require(parts.queryItems)
        #expect(fields.map(\.name).sorted() == ["actual", "template", "title"])
        #expect(fields.first { $0.name == "template" }?.value == "bug_report.yml")
        #expect(fields.first { $0.name == "title" }?.value == "[Bug] Video & Audio: Insufficient Disk Space")
        #expect(
            fields.first { $0.name == "actual" }?.value
                == "Area: Video & Audio\nOperation: video.convert\nFailure: Insufficient Disk Space")
        for value in ["1.2.0", "26.1.0", "arm64", "true", "false"] {
            #expect(!draft.formattedReport().contains(value))
            #expect(!url.absoluteString.contains(value))
        }
        draft.includesEnvironment = true
        let detailed = try #require(draft.gitHubIssueURL())
        let expanded = try #require(URLComponents(url: detailed, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(expanded.map(\.name).sorted() == ["actual", "logs", "macos", "template", "title", "version"])
        #expect(expanded.first { $0.name == "version" }?.value == "1.2.0 (42)")
        #expect(expanded.first { $0.name == "macos" }?.value == "macOS 26.1.0 (arm64)")
        let health = try #require(expanded.first { $0.name == "logs" }?.value)
        #expect(
            health == """
                Finder extension enabled: true
                Installed in Applications: true
                Translocated: false
                Accessibility trusted: false
                Bundled tools ready: true
                History healthy: true
                """)
        #expect(draft.formattedReport().contains(health))
        #expect(detailed.absoluteString.utf8.count <= 6_000)
    }

    @Test func untrustedVersionFieldsFailClosed() throws {
        for secret in [
            "private.example.com", "/Users/alice", "alice", "1.2.3\nalice", String(repeating: "9", count: 6001),
        ] {
            let unsafe = IssueEnvironmentSummary(
                appVersion: secret, macOSVersion: secret, architecture: secret, finderExtensionEnabled: false,
                installedInApplications: false, isTranslocated: false, accessibilityTrusted: false,
                bundledToolsReady: true, historyHealthy: false)
            let draft = IssueReportDraft(includesEnvironment: true, environment: unsafe)
            #expect(unsafe.appVersion == "unknown")
            #expect(unsafe.macOSVersion == "unknown")
            #expect(unsafe.architecture == "unknown")
            #expect(!draft.formattedReport().contains(secret))
            let url = try #require(draft.gitHubIssueURL())
            #expect(url.absoluteString.utf8.count <= 6_000)
            #expect(!url.absoluteString.contains(secret))
        }
    }

    @Test func noNetworkOrWebViewAPIsInDiagnostics() throws {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "App/Sources/Diagnostics")
        let sources = try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "swift" }
        #expect(
            Set(sources.map(\.lastPathComponent)).isSuperset(of: [
                "DiagnosticsSnapshot.swift", "DiagnosticsWindow.swift", "IssueReport.swift", "IssueReportView.swift",
            ]))
        let forbidden = [
            "URL" + "Session", "NW" + "Connection", "CF" + "Socket", "SCNetwork" + "Reachability",
            "WK" + "WebView", "import " + "Network",
        ]
        for source in sources {
            let contents = try String(contentsOf: source, encoding: .utf8)
            for api in forbidden { #expect(!contents.contains(api), "\(source.lastPathComponent) references \(api)") }
        }
    }

    @Test func localRedactionPreservesErrorIdentifiers() {
        let prefix = "[jobs] NSCocoaErrorDomain Code=257"
        for (input, expected) in [
            ("/Users/alice/Desktop/給与明細_2026.pdf", "<redacted-path>"),
            ("/Users/alice/Documents/診療記録 (山田花子).pdf", "<redacted-path>"),
            ("/Users/alice/Documents/O'Neil [family]/Alice Jones.pdf", "<redacted-path>"),
            ("/Volumes/Home/John’s [private] notes (copy).pdf", "<redacted-path>"),
            ("'/Users/alice/Documents/Clients' [John Smith].pdf'", "<redacted-path>"),
            ("/Library/Application Support/John Smith's [private].pdf", "<redacted-path>"),
            ("file:///Users/alice/Documents/診療記録 (山田花子).pdf", "<redacted-url>"),
            (
                "/Users/alice/Documents/[診療記録] (山田花子).pdf: NSCocoaErrorDomain Code=260",
                "<redacted-path>: NSCocoaErrorDomain Code=260"
            ),
            ("/Volumes/Private/report.csv", "<redacted-path>"), ("~/foo/bar", "<redacted-path>"),
            ("/private/var/tmp/a", "<redacted-path>"), ("/var/log/user", "<redacted-path>"),
            ("/tmp/path", "<redacted-path>"), ("/a/b", "<redacted-path>"),
            (
                "Failed to read /Users/alice/Private Files/給与 明細.pdf (NSCocoaErrorDomain 260)",
                "Failed to read <redacted-path> (NSCocoaErrorDomain 260)"
            ),
            ("'給与明細.pdf'", "'‹redacted›'"), ("‘給与明細.pdf’", "“<redacted>”"),
            ("Local logs couldn't be read", "Local logs couldn't be read"),
            ("can't read 'report.txt' and didn't retry", "can't read '‹redacted›' and didn't retry"),
            ("api_key=example_private_value", "<redacted-secret>"),
            ("Cookie: id=aa; session=bbb", "Cookie: <redacted-secret>"),
            ("Authorization: Bearer abc123", "<redacted-secret>"),
            ("Authorization: Basic ZHVtbXk6ZmFrZQ==", "<redacted-secret>"),
            ("authorization: bAsIc a/v+g123== (NSURLErrorDomain -1013)", "<redacted-secret> (NSURLErrorDomain -1013)"),
            ("Authorization: Digest nonce=fake, opaque=example", "<redacted-secret>"),
            (
                "Proxy-Authorization: Negotiate fake.sample (NSURLErrorDomain -1013)",
                "<redacted-secret> (NSURLErrorDomain -1013)"
            ),
            ("file%3A%2F%2F%2FUsers%2Falice%2Fsecret.pdf", "<redacted-url>"),
            ("https://private.example.com/video?token=abcdef0123456789", "<redacted-url>"),
            ("http://private.example.com", "<redacted-url>"), ("file:///Users/alice/test", "<redacted-url>"),
            (#""secret.mov""#, "“<redacted>”"), ("“secret.mov”", "“<redacted>”"), ("「秘密.pdf」", "“<redacted>”"),
            (String(repeating: "aB", count: 32), "<redacted-secret>"), ("Bearer eyJ.sample", "<redacted-secret>"),
            ("password=abc", "<redacted-secret>"), ("token: secret-value", "<redacted-secret>"),
            ("refresh_token=abc123", "<redacted-secret>"),
        ] {
            #expect(DiagnosticsLogRedactor.redact("\(prefix) \(input)") == "\(prefix) \(expected)")
        }
    }

    @Test func diagnosticsReportFailedPersistenceWithoutRetryingIt() async throws {
        let root = try PreviewImageFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let history = HistoryStore(supportDirectory: root)
        let checkpoint = root.appending(path: "history.json")
        try FileManager.default.createDirectory(at: checkpoint, withIntermediateDirectories: false)
        await #expect(throws: (any Error).self) { try await history.clear() }
        try FileManager.default.removeItem(at: checkpoint)

        let snapshot = await DiagnosticsSnapshot.capture(history: history, menuFile: root.appending(path: "menu.json"))
        #expect(snapshot.acceptingWork)
        #expect(!snapshot.environment.historyHealthy)
        #expect(!FileManager.default.fileExists(atPath: checkpoint.path))
        #expect(snapshot.diagnostics.formattedReport().contains("History healthy: false"))
        let url = try #require(snapshot.diagnostics.gitHubIssueURL())
        let fields = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(fields.first { $0.name == "logs" }?.value?.contains("History healthy: false") == true)
    }

    @Test func folderAccessUsesOnlyKnownStatuses() async throws {
        let root = try PreviewImageFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let locations: [FolderAccessStore.Location] = [
            .init(id: "readable", url: root, removable: false, status: .readable),
            .init(id: "denied", url: root, removable: false, status: .denied),
            .init(id: "missing", url: root, removable: true, status: .unavailable),
            .init(id: "stale", url: root, removable: true, status: .readable, registrationAvailable: false),
            .init(id: "unchecked", url: root, removable: false),
            .init(id: "checking", url: root, removable: false, status: .checking),
        ]
        let snapshot = await DiagnosticsSnapshot.capture(
            history: HistoryStore(supportDirectory: root), menuFile: root.appending(path: "menu.json"),
            folders: locations)
        #expect(snapshot.folderAccess.readable == 1)
        #expect(snapshot.folderAccess.unavailable == 3)
        #expect(snapshot.folderAccess.unchecked == 2)
    }

    @Test func failuresStayTypedInActivityAndPanels() async throws {
        let context = IssueFailureContext(
            area: .mediaDownload, operation: .folderDownloadMedia, category: .networkOrExtractorFailed)
        let error = EngineError.decodeFailed("https://private.example.com/video")
        let problem = ActivityProblem(error, file: "private.mov", download: true)
        #expect(problem.isFailure && problem.reportContext == context)
        #expect(!ActivityProblem(.cancelled, file: "").isFailure)
        #expect(
            IssueFailureContext(error: .permissionDenied(.desktop), operation: .imageConvert).area == .imagesAndPhotos)
        #expect(IssueFailureCategory(error: .permissionDenied(.downloads)) == .permissionDenied)
        #expect(IssueFailureCategory(error: .invalidInput(.unpreservedStreams([.audio]))) == .unpreservedStreams)
        #expect(IssueFailureCategory(error: .unsupportedCodec("private")) == .unsupportedFormat)
        #expect(IssueFailureCategory(error: .commitFailed("private"), operation: .folderRename) == .renameConflict)
        #expect(IssueFailureCategory(error: .renameUnsupportedVolume, operation: .folderRename) == .volumeUnsupported)
        #expect(
            IssueFailureCategory(error: .renameRecoveryRequired, operation: .folderRename) == .historyOrRecoveryFailed)
        #expect(IssueFailureCategory(error: .fallbackToolMissing) == .toolUnavailable)
        let outcome = BatchOutcome(
            batchID: UUID(), operation: .folderDownloadMedia, inputs: [[]], outcomes: [.failed(error)],
            clipboardText: nil, reportText: nil, record: nil, historyFailed: true, details: [ItemDetails()])
        let failures = ActivityResult(outcome, fileNames: ["private.mov"]).problems.compactMap(\.reportContext)
        #expect(failures.map(\.category) == [.networkOrExtractorFailed, .historyOrRecoveryFailed])
        #expect(failures.allSatisfy { $0.operation == .folderDownloadMedia })
        var reported: [IssueFailureContext] = []
        let panel = PanelFailure(
            message: problem.message, close: {}, reportContext: context, reportIssue: { reported.append($0) })
        try await withWindow(panel) { host in
            #expect(reported.isEmpty)
            try await HostedControl.press(String(localized: "Report Issue…"), in: host)
            #expect(reported == [context])
        }
    }

    @Test func windowUsesLocalHealthAndOnlyExplicitClicksOpenGitHub() async throws {
        try #require(!HostConfiguration.current.interactive)
        var opened: [URL] = []
        let opener: @MainActor (URL) -> Bool = {
            opened.append($0)
            return true
        }
        let root = try PreviewImageFixtures.directory()
        defer { try? FileManager.default.removeItem(at: root) }
        let history = HistoryStore(supportDirectory: root)
        let catalog = root.appending(path: "menu.json")
        #expect(DiagnosticsSnapshot.MenuStatus.read(catalog) == .missing)
        try Data(#"{"schema":-1}"#.utf8).write(to: catalog)
        #expect(DiagnosticsSnapshot.MenuStatus.read(catalog) == .invalid)
        let secret = String(repeating: "cafe", count: 16)
        try MenuFile(
            token: secret, hostAvailable: true, entries: [.init(op: .imageEdit, preset: nil, path: ["alice"])],
            kinds: [:]
        )
        .encoded().write(to: catalog)
        let snapshot = await DiagnosticsSnapshot.capture(
            history: history, menuFile: catalog,
            finder: {
                .init(previewEnabled: true, previewDocked: false, storageBarEnabled: true, storageBarVisible: true)
            },
            organization: { (3, 5) },
            recentDownloadFailure: .networkOrExtractorFailed)
        #expect(snapshot.menu == .valid(entries: 1))
        #expect(snapshot.historyRecords == 0 && !snapshot.historySetAside)
        #expect(snapshot.environment.historyHealthy)
        #expect(snapshot.finder?.previewEnabled == true && snapshot.finder?.previewDocked == false)
        #expect(snapshot.finder?.storageBarVisible == true)
        #expect(snapshot.organization?.watchers == 3 && snapshot.organization?.held == 5)
        #expect(snapshot.recentDownloadFailure == .networkOrExtractorFailed)
        #expect(!snapshot.diagnostics.formattedReport().contains(secret))
        #expect(!snapshot.diagnostics.formattedReport().contains("alice"))
        let diagnosticsURL = try #require(snapshot.diagnostics.gitHubIssueURL())
        #expect(!diagnosticsURL.absoluteString.contains(secret))
        #expect(DiagnosticsSnapshot.Tool.available(in: root).isEmpty)
        let diagnostics = DiagnosticsWindow(snapshot: { snapshot }, opener: opener)
        defer { diagnostics.close() }
        var reports = 0
        let main = MainMenu.make(
            openSettings: {}, openActivity: {}, openDiagnostics: diagnostics.show, reportIssue: { reports += 1 })
        let help = try #require(main.item(withTitle: String(localized: "Help"))?.submenu)
        try #require(help.items.first?.title == String(localized: "Report Issue…"))
        help.performActionForItem(at: 0)
        #expect(reports == 1)
        let windows = try #require(main.item(withTitle: String(localized: "Window"))?.submenu)
        try #require(windows.items.count >= 2)
        #expect(windows.items[0].title == String(localized: "Show Activity"))
        #expect(windows.items[1].title == String(localized: "Diagnostics & Logs…"))
        windows.performActionForItem(at: 1)
        let window = try #require(NSApp.windows.first { $0.frameAutosaveName == "Diagnostics" && $0.isVisible })
        #expect(window.level == .belowDesktop)
        #expect(window.minSize == NSSize(width: 700, height: 480))
        #expect(window.styleMask.contains([.titled, .closable, .miniaturizable, .resizable]))
        let content = try #require(window.contentView)
        try await PreviewFixtures.withAccessibilityEnabled {
            let ready = try await PreviewFixtures.waitUntil {
                PreviewFixtures.visibleTexts(in: content).contains {
                    $0.contains(String(localized: "Finder extension"))
                }
            }
            #expect(ready)
        }
        #expect(opened.isEmpty)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        let draft = IssueReportDraft(environment: environment)
        let view = IssueReportView(draft: draft, pasteboard: pasteboard, opener: opener)
        try await withWindow(view) { host in
            try await HostedControl.press(String(localized: "Copy Report"), in: host)
            #expect(pasteboard.string(forType: .string) == draft.formattedReport())
            try await HostedControl.press(String(localized: "Include Environment Information"), in: host)
            try await HostedControl.press(String(localized: "Copy Report"), in: host)
            var expanded = draft
            expanded.includesEnvironment = true
            #expect(pasteboard.string(forType: .string) == expanded.formattedReport())
            #expect(opened.isEmpty)
            try await HostedControl.press(String(localized: "Open GitHub Issue Page"), in: host)
            #expect(opened.count == 1)
            #expect(opened.first?.host == "github.com")
            #expect(opened.first?.path == "/TKY-27/MacEase/issues/new")
            #expect(opened.first == expanded.gitHubIssueURL())
        }
    }

    private func withWindow<Content: View>(_ view: Content, run: (NSView) async throws -> Void) async throws {
        try #require(!HostConfiguration.current.interactive)
        try await PreviewFixtures.withAccessibilityEnabled {
            let host = NSHostingView(rootView: view)
            let window = NSWindow(
                contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.setContentSize(host.fittingSize)
            HostConfiguration.current.present(window)
            defer { window.close() }
            try await run(host)
        }
    }
}
