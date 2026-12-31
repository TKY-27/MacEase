import ApplicationServices
import Engine
import Foundation
import Synchronization
import os

enum FinderWindowView: Equatable, Sendable {
    case icon, list, column, gallery, unknown

    var showsIconSizeSlider: Bool { self == .icon || self == .unknown }
}

@MainActor
final class FinderSelectionReader {
    struct Selection: Sendable {
        let windowID: UInt32
        let urls: [URL]
        /// Nil for Recents, searches and similar windows.
        var folder: URL? = nil
        var view: FinderWindowView = .unknown
        // Includes items without a local file URL.
        var skipped = 0
        var totalBytes: Int64?
        var finderReferences: Data?

        var count: Int { urls.count + skipped }

        func matchesFiles(in other: Self) -> Bool {
            skipped == 0 && other.skipped == 0 && windowID == other.windowID && folder == other.folder
                && urls == other.urls
        }
    }

    enum Failure: Error {
        case automationDenied, timedOut, unavailable
    }

    // Finder.sdef ecvw enumerator codes.
    private enum ViewCode {
        static let icon: OSType = 0x6963_6E76
        static let list: OSType = 0x6C73_7677
        static let column: OSType = 0x636C_7677
        static let gallery: OSType = 0x666C_7677
    }

    private struct PendingRequest {
        var asking: Bool
        let measuring: Selection?
        let isCurrent: @MainActor () -> Bool
        let completion: @MainActor (Result<Selection, Failure>) -> Void
    }

    private let requestConsent: @Sendable (Bool) -> Failure?
    private let readSelection: @Sendable (Selection?) -> Result<Selection, Failure>
    let sizeReader: FinderSelectionReader?
    private let queue = DispatchQueue(label: "io.github.tky27.MacEase.finder-selection", qos: .userInitiated)
    private(set) var inFlight = false
    private var pending: PendingRequest?
    private var authorized = false

    convenience init() {
        let worker = ScriptWorker(includingSizes: false)
        let sizes = ScriptWorker(includingSizes: true)
        self.init(
            requestConsent: { worker.requestConsent(asking: $0) },
            readSelection: { worker.read() }, readSizes: { sizes.read(measuring: $0) })
    }

    init(
        requestConsent: @escaping @Sendable (Bool) -> Failure?,
        readSelection: @escaping @Sendable () -> Result<Selection, Failure>,
        readSizes: (@Sendable (Selection) -> Result<Selection, Failure>)? = nil
    ) {
        self.requestConsent = requestConsent
        self.readSelection = { _ in readSelection() }
        sizeReader = readSizes.map { FinderSelectionReader(requestConsent: requestConsent, measure: $0) }
    }

    private init(
        requestConsent: @escaping @Sendable (Bool) -> Failure?,
        measure: @escaping @Sendable (Selection) -> Result<Selection, Failure>
    ) {
        self.requestConsent = requestConsent
        readSelection = { selection in
            guard let selection else { return .failure(.unavailable) }
            return measure(selection)
        }
        sizeReader = nil
    }

    // Without asking, undetermined consent counts as denied.
    func read(
        asking: Bool, measuring: Selection? = nil, isCurrent: @escaping @MainActor () -> Bool,
        completion: @escaping @MainActor (Result<Selection, Failure>) -> Void
    ) {
        // The newest runs; a queued prompt survives.
        pending = PendingRequest(
            asking: asking || pending?.asking == true, measuring: measuring,
            isCurrent: isCurrent, completion: completion)
        guard !inFlight else { return }
        inFlight = true
        Task {
            // Coalesce simultaneous focus and window changes.
            while let request = pending {
                pending = nil
                await perform(request)
            }
            inFlight = false
        }
    }

    // Preview turned off; strip polls stay silent.
    func cancelConsentRequests() {
        pending?.asking = false
    }

    private func perform(_ request: PendingRequest) async {
        guard request.isCurrent() else { return }
        if !authorized {
            let failure = await withCheckedContinuation { continuation in
                queue.async { [requestConsent] in
                    continuation.resume(returning: requestConsent(request.asking))
                }
            }
            if let failure {
                if request.isCurrent() { request.completion(.failure(failure)) }
                return
            }
            authorized = true
            guard request.isCurrent() else { return }
        }
        let result = await withCheckedContinuation { continuation in
            queue.async { [readSelection, measuring = request.measuring] in
                continuation.resume(returning: readSelection(measuring))
            }
        }
        if case .failure(.automationDenied) = result { authorized = false }
        if request.isCurrent() { request.completion(result) }
    }

    // Blocks until Finder answers.
    nonisolated static func automationPermission(asking: Bool) -> OSStatus {
        let finder = NSAppleEventDescriptor(bundleIdentifier: "com.apple.finder")
        return withExtendedLifetime(finder) {
            guard let target = finder.aeDesc else { return OSStatus(paramErr) }
            return AEDeterminePermissionToAutomateTarget(target, typeWildCard, typeWildCard, asking)
        }
    }

    nonisolated static func parse(
        _ response: NSAppleEventDescriptor, measuring expected: Selection? = nil
    ) -> Result<Selection, Failure> {
        guard response.descriptorType == typeAEList, (3...6).contains(response.numberOfItems),
            let identifier = response.atIndex(1), identifier.int32Value > 0,
            let selection = response.atIndex(2), selection.descriptorType == typeAEList
        else { return .failure(.unavailable) }
        // Recents and searches report no folder.
        let folder = response.atIndex(3).flatMap(localFileURL)
        let references = response.atIndex(6)
        if let references {
            guard references.descriptorType == typeAEList,
                references.numberOfItems == (expected?.count ?? selection.numberOfItems)
            else { return .failure(.unavailable) }
        }
        if var expected {
            guard expected.windowID == UInt32(identifier.int32Value), expected.folder == folder,
                expected.skipped == 0, let references, expected.finderReferences == references.data
            else { return .failure(.unavailable) }
            expected.totalBytes = totalBytes(response.atIndex(5), count: expected.count)
            return .success(expected)
        }
        var urls: [URL] = []
        if selection.numberOfItems > 0 {
            for index in 1...selection.numberOfItems {
                if let url = selection.atIndex(index).flatMap(localFileURL) { urls.append(url) }
            }
            // One odd item never hides the rest.
            guard !urls.isEmpty else { return .failure(.unavailable) }
        }
        let view = response.atIndex(4).map(windowView) ?? .unknown
        return .success(
            Selection(
                windowID: UInt32(identifier.int32Value), urls: urls, folder: folder, view: view,
                skipped: selection.numberOfItems - urls.count,
                totalBytes: selection.numberOfItems == urls.count
                    ? totalBytes(response.atIndex(5), count: urls.count) : nil,
                finderReferences: references?.data))
    }

    // Only complete selections have a total.
    nonisolated private static func totalBytes(_ sizes: NSAppleEventDescriptor?, count: Int) -> Int64? {
        guard count > 0, let sizes, sizes.descriptorType == typeAEList, sizes.numberOfItems == count else { return nil }
        var total: Int64 = 0
        for index in 1...count {
            guard let value = sizes.atIndex(index) else { return nil }
            let bytes: Int64
            switch value.descriptorType {
            case typeSInt32: bytes = Int64(value.int32Value)
            case typeSInt64:
                guard value.data.count == MemoryLayout<Int64>.size else { return nil }
                bytes = value.data.withUnsafeBytes { $0.loadUnaligned(as: Int64.self) }
            case typeIEEE64BitFloatingPoint:
                guard let integer = Int64(exactly: value.doubleValue) else { return nil }
                bytes = integer
            default: return nil
            }
            guard bytes >= 0, bytes <= Int64.max - total else { return nil }
            total += bytes
        }
        return total
    }

    nonisolated private static func localFileURL(_ descriptor: NSAppleEventDescriptor) -> URL? {
        guard let address = descriptor.stringValue, !address.isEmpty,
            let url = URL(string: address), url.isFileURL, !url.path.isEmpty,
            url.host == nil || url.host == "" || url.host == "localhost"
        else { return nil }
        return url
    }

    nonisolated static func windowView(_ descriptor: NSAppleEventDescriptor) -> FinderWindowView {
        if descriptor.descriptorType == typeEnumerated {
            switch descriptor.enumCodeValue {
            case ViewCode.icon: return .icon
            case ViewCode.list: return .list
            case ViewCode.column: return .column
            case ViewCode.gallery: return .gallery
            default: return .unknown
            }
        }
        switch descriptor.stringValue?.lowercased() {
        case "icnv", "icon view": return .icon
        case "lsvw", "list view": return .list
        case "clvw", "column view": return .column
        case "flvw", "flow view", "group view", "gallery view": return .gallery
        default: return .unknown
        }
    }

    final class ScriptWorker: Sendable {
        private let script = Mutex<NSAppleScript?>(nil)
        private let includingSizes: Bool
        private let loggedSilentDenial = Mutex(false)
        private let logger = Logger(category: "finder-preview")
        private static let deniedCodes = [Int(errAEEventNotPermitted), Int(errAEEventWouldRequireUserConsent)]
        private static let timeoutCode = Int(errAETimeout)

        init(includingSizes: Bool) {
            self.includingSizes = includingSizes
        }

        static func source(includingSizes: Bool) -> String {
            """
            with timeout of 2 seconds
                tell application id "com.apple.finder"
                    if (count of windows) is 0 then return {0, {}, "", ""}
                    set windowID to id of front window
                    set selectedURLs to {}
                    set chosenFiles to get selection
                    set folderURL to ""
                    try
                        set folderURL to URL of (target of front window)
                    on error number errNum
                        if errNum is \(timeoutCode) then error number errNum
                    end try
                    set viewMode to ""
                    set lastSizes to {}
                    if \(includingSizes) then
                        set lastRead to current date
                        try
                            repeat with selectedFile in chosenFiles
                                if (current date) - lastRead > 1 then exit repeat
                                if (class of selectedFile) is not in {document file, file, alias file, internet location file, clipping} then exit repeat
                                set end of lastSizes to size of selectedFile
                            end repeat
                        on error number errNum
                            if errNum is \(timeoutCode) then error number errNum
                            set lastSizes to {}
                        end try
                    else
                        try
                            set viewMode to current view of front window
                        on error number errNum
                            if errNum is \(timeoutCode) then error number errNum
                        end try
                        if (count chosenFiles) > 1 then
                            try
                                set addresses to get URL of selection
                                if class of addresses is list and (count addresses) is (count chosenFiles) and addresses does not contain missing value then set selectedURLs to addresses
                            on error number errNum
                                if errNum is \(timeoutCode) then error number errNum
                            end try
                        end if
                        if selectedURLs is {} then
                            repeat with selectedFile in chosenFiles
                                try
                                    set end of selectedURLs to URL of selectedFile
                                on error number errNum
                                    if errNum is \(timeoutCode) then error number errNum
                                    set end of selectedURLs to missing value
                                end try
                            end repeat
                        end if
                    end if
                    if windowID is not id of front window then return {0, {}, "", ""}
                    if chosenFiles is not (get selection) then return {0, {}, "", ""}
                    return {windowID, selectedURLs, folderURL, viewMode, lastSizes, chosenFiles}
                end tell
            end timeout
            """
        }

        func requestConsent(asking: Bool) -> Failure? {
            let permission = FinderSelectionReader.automationPermission(asking: asking)
            if permission == noErr {
                loggedSilentDenial.withLock { $0 = false }
                return nil
            }
            return rejected(Int(permission), silent: !asking)
        }

        func read(measuring selection: Selection? = nil) -> Result<Selection, Failure> {
            script.withLock { compiled in
                var failure: NSDictionary?
                if compiled == nil {
                    guard let candidate = NSAppleScript(source: Self.source(includingSizes: includingSizes)),
                        candidate.compileAndReturnError(&failure)
                    else { return .failure(rejected((failure?[NSAppleScript.errorNumber] as? NSNumber)?.intValue)) }
                    compiled = candidate
                }
                guard let compiled else { return .failure(.unavailable) }
                let response = compiled.executeAndReturnError(&failure)
                if let failure {
                    let code = (failure[NSAppleScript.errorNumber] as? NSNumber)?.intValue
                    return .failure(rejected(code))
                }
                let parsed = FinderSelectionReader.parse(response, measuring: selection)
                if case .failure = parsed {
                    logger.error("Finder returned an unusable selection response")
                }
                return parsed
            }
        }

        private func rejected(_ code: Int?, silent: Bool = false) -> Failure {
            let failure: Failure =
                switch code {
                case let code? where Self.deniedCodes.contains(code): .automationDenied
                case Self.timeoutCode: .timedOut
                default: .unavailable
                }
            if silent, failure == .automationDenied {
                let alreadyLogged = loggedSilentDenial.withLock { logged in
                    defer { logged = true }
                    return logged
                }
                if !alreadyLogged {
                    logger.error("Finder selection request failed: \(code ?? 0)")
                }
            } else {
                logger.error("Finder selection request failed: \(code ?? 0)")
            }
            return failure
        }
    }
}
