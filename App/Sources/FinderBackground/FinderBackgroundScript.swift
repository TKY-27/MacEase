import Carbon
import Engine
import Foundation
import Synchronization
import os

/// Uses only Finder's published scripting dictionary.
final class FinderBackgroundScript: Sendable {
    enum Failure: Error, Equatable {
        case automationDenied, folderOpen, windowsUnknown, unavailable
    }

    private let compiled = Mutex<NSAppleScript?>(nil)
    private let queue = DispatchQueue(label: "io.github.tky27.MacEase.finder-background", qos: .userInitiated)
    private let logger = Logger(category: "finder-background")

    // Open windows overwrite options when they close.
    private static let source = """
        on applypicture(folderPath, picturePath)
            set folderAlias to (POSIX file folderPath) as alias
            set pictureName to ((POSIX file picturePath) as alias) as text
            with timeout of 10 seconds
                tell application id "com.apple.finder"
                    set chosenFolder to folder folderAlias
                    set address to URL of chosenFolder
                    repeat with shown in (get Finder windows)
                        set shownAddress to ""
                        try
                            set shownAddress to URL of (target of shown)
                        on error number errNum
                            if errNum is \(errAETimeout) then error number errNum
                            return "unknown"
                        end try
                        if shownAddress is address then return "open"
                    end repeat
                    set background picture of icon view options of container window of chosenFolder to file pictureName
                end tell
            end timeout
            return "done"
        end applypicture

        on openaddresses()
            set addresses to {}
            with timeout of 10 seconds
                tell application id "com.apple.finder"
                    repeat with shown in (get Finder windows)
                        set shownAddress to ""
                        try
                            set shownAddress to URL of (target of shown)
                        on error number errNum
                            if errNum is \(errAETimeout) then error number errNum
                            return "unknown"
                        end try
                        set end of addresses to shownAddress
                    end repeat
                end tell
            end timeout
            return addresses
        end openaddresses

        on contentsize()
            with timeout of 10 seconds
                tell application id "com.apple.finder"
                    if (count of Finder windows) is 0 then return {}
                    set {leftEdge, topEdge, rightEdge, bottomEdge} to bounds of Finder window 1
                    return {rightEdge - leftEdge, bottomEdge - topEdge, sidebar width of Finder window 1}
                end tell
            end timeout
        end contentsize
        """

    func requestAccess() async throws {
        let status = await onQueue { FinderSelectionReader.automationPermission(asking: true) }
        guard status == noErr else {
            throw [Int(errAEEventNotPermitted), Int(errAEEventWouldRequireUserConsent)].contains(Int(status))
                ? Failure.automationDenied : Failure.unavailable
        }
    }

    func apply(_ picture: URL, to folder: URL) async throws {
        switch try await call("applypicture", [folder.path, picture.path]).text {
        case "done": return
        case "open": throw Failure.folderOpen
        case "unknown": throw Failure.windowsUnknown
        default: throw Failure.unavailable
        }
    }

    func openFolders() async throws -> [URL] {
        let reply = try await call("openaddresses", [])
        guard reply.text != "unknown" else { throw Failure.windowsUnknown }
        // Recents and searches have no address.
        return reply.texts.compactMap { URL(string: $0) }.filter(\.isFileURL)
    }

    /// Nil without a Finder window.
    func frontContentSize() async throws -> CGSize? {
        let numbers = try await call("contentsize", []).numbers
        guard numbers.count == 3 else { return nil }
        return CGSize(width: max(numbers[0] - max(numbers[2], 0), 1), height: max(numbers[1], 1))
    }

    private struct Reply: Sendable {
        let text: String?
        let texts: [String]
        let numbers: [Int]
    }

    private func call(_ handler: String, _ arguments: [String]) async throws -> Reply {
        try await onQueue { [self] in
            Result { try run(handler, arguments) }
        }.get()
    }

    private func onQueue<Value: Sendable>(_ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }

    private func run(_ handler: String, _ arguments: [String]) throws -> Reply {
        try compiled.withLock { script in
            var failure: NSDictionary?
            if script == nil {
                guard let candidate = NSAppleScript(source: Self.source), candidate.compileAndReturnError(&failure)
                else { throw rejected(failure) }
                script = candidate
            }
            let parameters = NSAppleEventDescriptor.list()
            for (index, argument) in arguments.enumerated() {
                parameters.insert(NSAppleEventDescriptor(string: argument), at: index + 1)
            }
            let event = NSAppleEventDescriptor(
                eventClass: AEEventClass(kASAppleScriptSuite), eventID: AEEventID(kASSubroutineEvent),
                targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                transactionID: AETransactionID(kAnyTransactionID))
            event.setDescriptor(
                NSAppleEventDescriptor(string: handler), forKeyword: AEKeyword(keyASSubroutineName))
            event.setDescriptor(parameters, forKeyword: AEKeyword(keyDirectObject))
            guard let response = script?.executeAppleEvent(event, error: &failure), failure == nil else {
                throw rejected(failure)
            }
            let count = response.numberOfItems
            let items = count > 0 ? (1...count).compactMap { response.atIndex($0) } : []
            return Reply(
                text: response.stringValue, texts: items.map { $0.stringValue ?? "" },
                numbers: items.map { Int($0.int32Value) })
        }
    }

    private func rejected(_ failure: NSDictionary?) -> Failure {
        let code = (failure?[NSAppleScript.errorNumber] as? NSNumber)?.intValue
        logger.error("Finder background request failed: \(code ?? 0)")
        return code == Int(errAEEventNotPermitted) ? .automationDenied : .unavailable
    }
}
