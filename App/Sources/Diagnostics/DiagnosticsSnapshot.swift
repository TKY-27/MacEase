import ApplicationServices
import Engine
import FinderSync
import Foundation
import MenuCatalog
import OSLog

struct DiagnosticsSnapshot: Sendable {
    enum MenuStatus: Equatable, Sendable {
        case missing, unreadable, invalid, valid(entries: Int)

        static func read(_ url: URL) -> Self {
            guard url.isFileURL, FileManager.default.fileExists(atPath: url.path) else { return .missing }
            guard let bytes = FileManager.default.contents(atPath: url.path) else { return .unreadable }
            guard let menu = try? MenuFile(json: bytes) else { return .invalid }
            return .valid(entries: menu.entries.count)
        }
    }

    enum Tool: String, CaseIterable, Sendable {
        case ytDLP = "yt-dlp"
        case ffmpeg, ffprobe, quickjs
        case galleryDL = "gallery-dl"
        case hatch = "macease-hatchzip"
        case age = "macease-age"
        case swiftOffice = "swiftoffice"
        case audio = "AI Audio"
        case upscaler = "Swin2SR"

        static func available(in resources: URL?) -> Set<Self> {
            guard let resources else { return [] }
            let files = FileManager.default
            func executable(_ path: String) -> Bool {
                files.isExecutableFile(atPath: resources.appending(path: path).path)
            }
            func readable(_ path: String) -> Bool {
                files.isReadableFile(atPath: resources.appending(path: path).path)
            }
            let libraries =
                (try? files.contentsOfDirectory(atPath: resources.appending(path: "media-tools/lib").path)) ?? []
            func module(_ name: String) -> Bool {
                executable("media-tools/bin/python3")
                    && libraries.contains {
                        $0.hasPrefix("python3.") && readable("media-tools/lib/\($0)/site-packages/\(name)/__main__.py")
                    }
            }
            return Set(
                allCases.filter { tool in
                    switch tool {
                    case .ytDLP: module("yt_dlp")
                    case .galleryDL: module("gallery_dl")
                    case .ffmpeg, .ffprobe: executable("media-tools/bin/\(tool.rawValue)")
                    case .quickjs: executable("media-tools/bin/qjs")
                    case .hatch, .age, .swiftOffice: executable(tool.rawValue)
                    case .audio:
                        executable("ai-audio/bin/sherpa-onnx-offline-denoiser")
                            && executable("ai-audio/bin/sherpa-onnx-offline-source-separation")
                            && ["gtcrn.onnx", "vocals.onnx", "accompaniment.onnx", "spleeter-verified.json"].allSatisfy
                            {
                                readable("ai-audio/models/\($0)")
                            }
                    case .upscaler: readable("upscaler/Swin2SR.mlmodelc/coremldata.bin")
                    }
                })
        }
    }

    struct FinderWindows: Sendable {
        let previewEnabled: Bool
        let previewDocked: Bool
        let storageBarEnabled: Bool
        let storageBarVisible: Bool
        var gesturesEnabled = false
        var gesturesMonitoring = false
        var finderAuthorized = false

        enum GestureStatus { case off, missingPermission, stopped, monitoring }

        func gestureStatus(trusted: Bool) -> GestureStatus {
            guard gesturesEnabled else { return .off }
            guard trusted && finderAuthorized else { return .missingPermission }
            return gesturesMonitoring ? .monitoring : .stopped
        }
    }

    let environment: IssueEnvironmentSummary
    let menu: MenuStatus
    let finder: FinderWindows?
    let folderAccess: (readable: Int, unavailable: Int, unchecked: Int)
    let tools: Set<Tool>
    let recentDownloadFailure: IssueFailureCategory?
    let organization: (watchers: Int, held: Int)?
    let historyRecords: Int
    let historySetAside: Bool
    let acceptingWork: Bool

    @MainActor
    static func capture(
        history: HistoryStore, menuFile: URL = HostConfiguration.current.menuFile,
        folders: [FolderAccessStore.Location] = [],
        finder: () -> FinderWindows? = { nil }, organization: () -> (watchers: Int, held: Int)? = { nil },
        recentDownloadFailure: IssueFailureCategory? = nil
    ) async -> Self {
        var windows = finder()
        if windows?.gesturesEnabled == true {
            windows?.finderAuthorized = await Task.detached(priority: .utility) {
                FinderSelectionReader.automationPermission(asking: false) == noErr
            }.value
        }
        let (menu, tools) = await Task.detached(priority: .utility) {
            (MenuStatus.read(menuFile), Tool.available(in: Bundle.main.resourceURL))
        }.value
        let status = await history.diagnosticStatus
        let metadata = Bundle.main.infoDictionary
        let version = metadata?["CFBundleShortVersionString"] as? String ?? ""
        let build = metadata?["CFBundleVersion"] as? String ?? ""
        let system = ProcessInfo.processInfo.operatingSystemVersion
        #if arch(arm64)
            let architecture = "arm64"
        #else
            let architecture = "x86_64"
        #endif
        let location = InstallLocation.current
        let environment = IssueEnvironmentSummary(
            appVersion: "\(version) (\(build))",
            macOSVersion: "\(system.majorVersion).\(system.minorVersion).\(system.patchVersion)",
            architecture: architecture, finderExtensionEnabled: FIFinderSyncController.isExtensionEnabled,
            installedInApplications: location.isInApplications, isTranslocated: location.isTranslocated,
            accessibilityTrusted: AXIsProcessTrusted(), bundledToolsReady: tools.count == Tool.allCases.count,
            historyHealthy: status.healthy)
        var access = (readable: 0, unavailable: 0, unchecked: 0)
        for folder in folders {
            switch folder.registrationAvailable ? folder.status : .unavailable {
            case .readable: access.readable += 1
            case .denied, .unavailable: access.unavailable += 1
            case .unchecked, .checking: access.unchecked += 1
            }
        }
        return Self(
            environment: environment, menu: menu, finder: windows, folderAccess: access,
            tools: tools, recentDownloadFailure: recentDownloadFailure, organization: organization(),
            historyRecords: status.records, historySetAside: status.setAside, acceptingWork: status.acceptingWork)
    }

    var diagnostics: IssueReportDraft {
        IssueReportDraft(includesEnvironment: true, environment: environment)
    }
}

enum DiagnosticsLogRedactor {
    static func redact(_ line: String) -> String {
        func errorIdentifier(in text: Substring) -> String {
            let identifier = text.firstMatch(
                of: #/:? [(\[]?(?:Error Domain=)?[A-Za-z0-9_.]+ErrorDomain (?:Code=)?-?[0-9]+[)\]]?/#)
            return identifier.map { String($0.output) } ?? ""
        }

        return
            line
            .replacing(#/(?i:\bCookie:[ \t]*[^\r\n]+)/#, with: "Cookie: <redacted-secret>")
            .replacing(#/(?i:\b(?:proxy-)?authorization[ \t]*[:=][^\r\n]+)/#) {
                "<redacted-secret>" + errorIdentifier(in: $0.0)
            }
            .replacing(#/(^|[^\w/])["'“‘「]?(?:(?i:(file)(?:://|%3a%2f%2f))|~?/[^\s/])[^\r\n]*/#) { path in
                // Punctuation can belong to the filename.
                let placeholder = path.2 == nil ? "<redacted-path>" : "<redacted-url>"
                return String(path.1) + placeholder + errorIdentifier(in: path.0)
            }
            .replacing(#/"[^"]+"|“[^”]+”|「[^」]+」|‘[^’\r\n]+’/#, with: "“<redacted>”")
            .replacingOccurrences(
                of: #"(?<![A-Za-z])'[^'\r\n]+'(?![A-Za-z])"#, with: "'‹redacted›'", options: .regularExpression
            )
            .replacing(#/(?i:(?:https?|file)(?:://|%3a%2f%2f))\S+/#, with: "<redacted-url>")
            .replacing(
                #/(?i:\b(?:api[_-]?key|session|auth|signature|sig|key)\s*[:=]\s*(?:(?:bearer|basic)\s+)?[^\s,;&"']+)/#,
                with: "<redacted-secret>"
            )
            .replacing(#/~?/[^\s/]+(?:/[^\s]*)?/#, with: "<redacted-path>")
            .replacing(
                #/(?i:\b(?:bearer|(?:(?:access|refresh|api|auth)[_-]?)?token|password|passwd|cookie(?!:)|secret)\b[\s:=]+\S+|[a-f0-9]{32,})/#,
                with: "<redacted-secret>")
    }
}

enum DiagnosticsLogReader {
    struct Entry: Sendable {
        let date: Date
        let category: String
        let level: OSLogEntryLog.Level
        let message: String
    }

    static func recent() async throws -> [Entry] {
        try await offMain {
            let store = try OSLogStore(scope: .currentProcessIdentifier)
            let cutoff = Date().addingTimeInterval(-3600)
            let predicate = NSPredicate(format: "subsystem == %@", Logger.subsystem)
            let entries = try store.getEntries(at: store.position(date: cutoff), matching: predicate)
            let latest = entries.lazy.compactMap { $0 as? OSLogEntryLog }.filter { $0.date >= cutoff }.suffix(300)
            return try latest.reversed().map { entry in
                try Task.checkCancellation()
                return Entry(
                    date: entry.date, category: DiagnosticsLogRedactor.redact(entry.category), level: entry.level,
                    message: DiagnosticsLogRedactor.redact(entry.composedMessage))
            }
        }
    }
}
