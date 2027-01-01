import Darwin
import Foundation
import Synchronization

struct MediaToolResult: Sendable {
    let stdout: Data
    var failure: MediaToolProcess.Failure?
}

final class MediaToolProcess: Sendable {
    struct Monitor: Sendable {
        let interval: Duration
        let tick: @Sendable () -> Void
    }

    enum WatchdogReset: Sendable {
        case output
        case transfer(URL)
        case line(@Sendable (String) -> Bool, directory: URL? = nil, standardError: Bool = false)

        init(matches: @escaping @Sendable (String) -> Bool) { self = .line(matches) }

        static func mediaTime(in directory: URL, standardError: Bool = false) -> Self {
            .line(StagedMediaFallback.makeProgressWatchdogReset(), directory: directory, standardError: standardError)
        }

        var directory: URL? {
            switch self {
            case .transfer(let directory): directory
            case .line(_, let directory, _): directory
            case .output: nil
            }
        }
    }

    enum Failure: Error, Equatable, Sendable {
        case timedOut
        case outputLimitExceeded
        case diskFull(String)
        case permissionDenied(String)
        case signalled(Int32)
        case exited(status: Int32, reason: String)

        func engineError(path: String) -> EngineError {
            switch self {
            case .timedOut:
                .decodeFailed(MediaToolProcess.timedOutMessage)
            case .outputLimitExceeded:
                .decodeFailed("Media metadata exceeds limit")
            case .diskFull(let detail):
                .commitFailed(detail)
            case .permissionDenied:
                .permissionDenied(PermissionLocation(path: path))
            case .signalled(let signal):
                .unexpected("Media tool terminated by signal \(signal)")
            case .exited(_, let reason):
                .decodeFailed(reason)
            }
        }

        // Legacy callers expect decodeFailed with specific messages.
        var legacyEngineError: EngineError {
            switch self {
            case .timedOut:
                .decodeFailed(MediaToolProcess.timedOutMessage)
            case .outputLimitExceeded:
                .decodeFailed("Media metadata exceeds limit")
            case .diskFull(let detail), .permissionDenied(let detail), .exited(_, let detail):
                .decodeFailed(detail)
            case .signalled(let signal):
                .decodeFailed("Media tool failed (exit \(signal))")
            }
        }
    }

    struct LineReader {
        let limit: Int
        private var buffer: [UInt8] = []
        private var discardingOverlongLine = false
        private static let retainedCapacityLimit = 4_096

        init(limit: Int = MediaToolProcess.lineLimit) {
            self.limit = max(0, limit)
        }

        var bufferedCount: Int { buffer.count }
        var isDiscarding: Bool { discardingOverlongLine }

        mutating func append(_ chunk: UnsafeBufferPointer<UInt8>, onLine: (String) -> Void) {
            var cursor = 0
            let count = chunk.count
            while cursor < count {
                let remaining = chunk[cursor..<count]
                guard let newline = remaining.firstIndex(of: 10) else {
                    if discardingOverlongLine { return }
                    let segmentLength = count - cursor
                    if segmentLength <= limit - buffer.count {
                        buffer.append(contentsOf: remaining)
                    } else {
                        buffer.removeAll(keepingCapacity: false)
                        discardingOverlongLine = true
                    }
                    return
                }
                if discardingOverlongLine {
                    discardingOverlongLine = false
                    cursor = newline + 1
                    continue
                }
                let segment = chunk[cursor..<newline]
                if buffer.isEmpty {
                    if segment.count <= limit {
                        onLine(String(decoding: segment, as: UTF8.self))
                    }
                } else if segment.count <= limit - buffer.count {
                    buffer.append(contentsOf: segment)
                    let text = String(decoding: buffer, as: UTF8.self)
                    buffer.removeAll(keepingCapacity: buffer.capacity <= Self.retainedCapacityLimit)
                    onLine(text)
                } else {
                    buffer.removeAll(keepingCapacity: false)
                }
                cursor = newline + 1
            }
        }
    }

    struct DiagnosticTail {
        let limit: Int
        private var bytes: [UInt8] = []
        private var writeOffset = 0

        init(limit: Int = MediaToolProcess.lineLimit) {
            self.limit = max(0, limit)
        }

        var count: Int { bytes.count }

        mutating func append(_ chunk: UnsafeBufferPointer<UInt8>) {
            guard limit > 0, !chunk.isEmpty else { return }
            if chunk.count >= limit {
                let start = chunk.count - limit
                bytes.removeAll(keepingCapacity: true)
                bytes.append(contentsOf: chunk[start...])
                writeOffset = 0
                return
            }
            if bytes.count < limit {
                let room = limit - bytes.count
                if chunk.count <= room {
                    bytes.append(contentsOf: chunk)
                    return
                }
                bytes.append(contentsOf: chunk[..<room])
                let overflow = chunk[room...]
                bytes.replaceSubrange(0..<overflow.count, with: overflow)
                writeOffset = overflow.count
                return
            }
            let tailSpace = limit - writeOffset
            if chunk.count <= tailSpace {
                bytes.replaceSubrange(writeOffset..<(writeOffset + chunk.count), with: chunk)
                writeOffset = (writeOffset + chunk.count) % limit
            } else {
                bytes.replaceSubrange(writeOffset..<limit, with: chunk[..<tailSpace])
                let wrapCount = chunk.count - tailSpace
                bytes.replaceSubrange(0..<wrapCount, with: chunk[tailSpace...])
                writeOffset = wrapCount
            }
        }

        func decodeUTF8() -> String {
            guard writeOffset != 0 else {
                return String(decoding: bytes, as: UTF8.self)
            }
            var ordered: [UInt8] = []
            ordered.reserveCapacity(bytes.count)
            ordered.append(contentsOf: bytes[writeOffset...])
            ordered.append(contentsOf: bytes[..<writeOffset])
            return String(decoding: ordered, as: UTF8.self)
        }
    }

    private struct FileActivity: Equatable {
        let size: Int64
        let seconds: Int
        let nanoseconds: Int

        static func snapshot(in directory: URL) throws -> [URL: Self] {
            var files: [URL: Self] = [:]
            var directories = [directory]
            while let current = directories.popLast() {
                for name in try FileManager.default.contentsOfDirectory(atPath: current.path) {
                    let url = current.appending(path: name)
                    var metadata = stat()
                    guard lstat(url.path, &metadata) == 0 else {
                        if errno == ENOENT { continue }
                        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                    }
                    switch metadata.st_mode & S_IFMT {
                    case S_IFDIR: directories.append(url)
                    case S_IFREG:
                        files[url] = Self(
                            size: metadata.st_size, seconds: metadata.st_mtimespec.tv_sec,
                            nanoseconds: metadata.st_mtimespec.tv_nsec)
                    default: break
                    }
                }
            }
            return files
        }
    }

    private struct State {
        var leader: pid_t?
        var leadsGroup = false
        /// Afterwards its numbers may name others.
        var reaped = false
        var cancelled = false
        var timedOut = false
        var overflowed = false
        var failure: (any Error)?
        var watchdog: (any DispatchSourceTimer)?
        // Nil while waiting on the caller.
        var progressSince: SuspendingClock.Instant?
        var channels: [DispatchIO] = []

        func stopTool() {
            guard !reaped, let leader else { return }
            precondition(leader > 1 && leader != getpgrp(), "Refusing to signal process group \(leader)")
            if leadsGroup { kill(-leader, SIGKILL) }
            kill(leader, SIGKILL)
        }
    }
    private let state = Mutex(State())
    private let output: AsyncStream<Data>.Continuation?

    init(output: AsyncStream<Data>.Continuation? = nil) {
        self.output = output
    }
    static let timedOutMessage = "Media tool timed out without progress"
    static let privateAddressMessage =
        "This link leads to a private or local network address; only public websites are supported"
    static let loginMessage = "This media requires login; only public media is supported"
    static let missingMediaMessage = "The media was not found; it may have been removed"
    static let refusedMessage = "The website refused the request or applied a rate limit"
    static let rateLimitMessage = "The website limited requests (HTTP 429). Wait a while, then retry."
    static let networkMessage = "The network transfer failed; retry when the connection is available"
    static let regionMessage =
        "This media is not available in your region; MacEase does not disguise your location"
    static let missingFragmentMessage = "Part of the stream could not be downloaded; retry later"
    static let streamOnlyMessage =
        "This media is only offered in a streaming format MacEase does not download, such as RTMP"
    private static let captureLimit = 32 * 1_024 * 1_024
    static let lineLimit = 65_536
    private static let readLength = 65_536
    private static let minimumMonitorInterval = Duration.milliseconds(50)
    private static let timeoutCheckDivisor: Int64 = 4

    func run(
        executable: URL, arguments: [String], directory: URL, tools: MediaDownloadTools,
        captureOutput: Bool = true, input: FileHandle? = nil, includeTLSCertificate: Bool = true,
        noProgressTimeout: Duration? = nil, watchdogReset: WatchdogReset? = nil,
        monitor: Monitor? = nil, keepsFailedOutput: Bool = false,
        line: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> MediaToolResult {
        do {
            return try await runTyped(
                executable: executable, arguments: arguments, directory: directory, tools: tools,
                captureOutput: captureOutput, input: input, includeTLSCertificate: includeTLSCertificate,
                noProgressTimeout: noProgressTimeout, watchdogReset: watchdogReset, monitor: monitor,
                keepsFailedOutput: keepsFailedOutput, line: line)
        } catch let failure as Failure {
            throw failure.legacyEngineError
        }
    }

    func runTyped(
        executable: URL, arguments: [String], directory: URL, tools: MediaDownloadTools?,
        captureOutput: Bool = true, input: FileHandle? = nil, includeTLSCertificate: Bool = true,
        noProgressTimeout: Duration? = nil, watchdogReset: WatchdogReset? = nil,
        monitor: Monitor? = nil, keepsFailedOutput: Bool = false,
        line: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> MediaToolResult {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                do {
                    try start(
                        executable: executable, arguments: arguments, directory: directory, tools: tools,
                        captureOutput: captureOutput, input: input, includeTLSCertificate: includeTLSCertificate,
                        noProgressTimeout: noProgressTimeout, watchdogReset: watchdogReset, monitor: monitor,
                        keepsFailedOutput: keepsFailedOutput, line: line
                    ) { continuation.resume(with: $0) }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            self.cancel()
        }
    }

    // Stalled input counts against the watchdog.
    func write(_ bytes: Data, to input: FileHandle) async throws {
        state.withLock { $0.progressSince = .now }
        defer { state.withLock { $0.progressSince = nil } }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .utility).async {
                continuation.resume(with: Result { try input.write(contentsOf: bytes) })
            }
        }
    }

    func cancel() {
        halt(\.cancelled)
    }

    func enforceResidentLimit(_ bytes: UInt64, failure: EngineError) {
        state.withLock { state in
            guard !state.reaped, let pid = state.leader, state.failure == nil else { return }
            var info = proc_taskinfo()
            let size = Int32(MemoryLayout<proc_taskinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size, info.pti_resident_size > bytes else {
                return
            }
            state.failure = failure
            state.stopTool()
        }
    }

    private func timeout() {
        halt(\.timedOut)
    }

    private func halt(_ reason: WritableKeyPath<State, Bool>) {
        state.withLock {
            $0[keyPath: reason] = true
            $0.stopTool()
            // A reaped tool's descendants may hold pipes.
            for channel in $0.channels { channel.close(flags: .stop) }
        }
    }

    private func recordLineProgress(for text: String, captures: Bool, watchdogReset: WatchdogReset?) {
        if case .transfer = watchdogReset {
            var since = SuspendingClock.now
            if let wait = text.prefixMatch(
                of: #/^\[download\] Sleeping ([0-9]{1,10}(?:\.[0-9]+)?) seconds /#),
                let seconds = Double(wait.1)
            {
                since += .seconds(seconds)
            }
            state.withLock { $0.progressSince = max($0.progressSince ?? since, since) }
        } else if case .line(let matches, _, let stderr) = watchdogReset, captures != stderr, matches(text) {
            state.withLock { $0.progressSince = .now }
        }
    }

    private static func timerInterval(timeout: Duration?, monitor: Duration?) -> Duration {
        var chosen = monitor ?? Duration.seconds(1)
        if let timeout {
            let quarter = timeout / timeoutCheckDivisor
            chosen = min(chosen, quarter)
        }
        return max(minimumMonitorInterval, chosen)
    }

    private func start(
        executable: URL, arguments: [String], directory: URL, tools: MediaDownloadTools?,
        captureOutput: Bool, input: FileHandle?, includeTLSCertificate: Bool,
        noProgressTimeout: Duration?, watchdogReset: WatchdogReset?, monitor: Monitor?, keepsFailedOutput: Bool,
        line: @escaping @Sendable (String) -> Void,
        completion: @escaping @Sendable (Result<MediaToolResult, any Error>) -> Void
    ) throws {
        let child = Process()
        child.executableURL = executable
        child.arguments = arguments
        child.standardInput = input ?? FileHandle.nullDevice
        child.currentDirectoryURL = directory
        var environment = [
            "HOME": directory.path, "TMPDIR": directory.path, "LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8",
            "PATH": "/usr/bin:/bin",
        ]
        if includeTLSCertificate, let tools {
            environment["PATH"] = tools.directory.path + ":/usr/bin:/bin"
            environment["SSL_CERT_FILE"] = "/etc/ssl/cert.pem"
        }
        child.environment = environment
        let standardOutput = Pipe()
        let standardError = Pipe()
        child.standardOutput = standardOutput
        child.standardError = standardError
        // Overcommit queue survives a saturated pool.
        let queue = DispatchQueue(label: "MediaToolProcess", qos: .utility)
        let capture = Mutex((bytes: Data(), count: 0))
        let diagnostics = Mutex(DiagnosticTail())
        // Two end-of-file events and termination.
        let pendingEvents = Mutex(3)
        let finish: @Sendable () -> Void = {
            let remaining = pendingEvents.withLock {
                $0 -= 1
                return $0
            }
            guard remaining == 0 else { return }
            self.state.withLock { $0.watchdog?.cancel() }
            completion(
                Result {
                    if self.state.withLock({ $0.timedOut }) { throw Failure.timedOut }
                    if self.state.withLock({ $0.cancelled }) { throw CancellationError() }
                    if let failure = self.state.withLock({ $0.failure }) { throw failure }
                    guard !self.state.withLock({ $0.overflowed }) else { throw Failure.outputLimitExceeded }
                    guard child.terminationReason == .exit else {
                        throw Failure.signalled(child.terminationStatus)
                    }
                    guard child.terminationStatus == 0 else {
                        let diagnosticsText = diagnostics.withLock { $0.decodeUTF8() }
                        let failure = Self.classifyExitFailure(
                            diagnostics: diagnosticsText, status: child.terminationStatus)
                        guard keepsFailedOutput else { throw failure }
                        return MediaToolResult(stdout: capture.withLock { $0.bytes }, failure: failure)
                    }
                    return MediaToolResult(stdout: capture.withLock { $0.bytes })
                })
        }
        // Process reaps the tool before calling this.
        child.terminationHandler = { _ in
            self.state.withLock { $0.reaped = true }
            queue.async { finish() }
        }
        defer { try? input?.close() }
        do {
            try state.withLock {
                guard !$0.cancelled else { throw CancellationError() }
                try child.run()
                let identifier = child.processIdentifier
                $0.leader = identifier
                // Process starts the tool as group leader.
                let group = getpgid(identifier)
                $0.leadsGroup = group == identifier || (group == -1 && errno == ESRCH)
                // A fed child idles until a write.
                if input == nil || $0.progressSince != nil { $0.progressSince = .now }
            }
        } catch {
            child.terminationHandler = nil
            throw error
        }
        do {
            try input?.close()
        } catch {
            // Report after the running child is reaped.
            state.withLock {
                $0.failure = error
                $0.stopTool()
            }
        }
        if noProgressTimeout != nil || monitor != nil {
            let interval = Self.timerInterval(timeout: noProgressTimeout, monitor: monitor?.interval)
            let intervalMilliseconds = max(
                1, Int(interval.components.seconds * 1_000 + interval.components.attoseconds / 1_000_000_000_000_000))
            // Separate queue survives slow line callbacks.
            let timer = DispatchSource.makeTimerSource(
                queue: DispatchQueue(label: "MediaToolProcess.watchdog", qos: .utility))
            timer.schedule(
                deadline: .now() + .milliseconds(intervalMilliseconds),
                repeating: .milliseconds(intervalMilliseconds))
            let previousFiles = Mutex([URL: FileActivity]())
            timer.setEventHandler { [weak self] in
                guard let self else { return }
                if let directory = watchdogReset?.directory {
                    do {
                        let snapshot = try FileActivity.snapshot(in: directory)
                        let changed = previousFiles.withLock { previous in
                            defer { previous = snapshot }
                            return snapshot != previous
                        }
                        if changed {
                            self.state.withLock { $0.progressSince = max($0.progressSince ?? .now, .now) }
                        }
                    } catch {
                        self.state.withLock {
                            $0.failure = error
                            $0.stopTool()
                        }
                        return
                    }
                }
                if let noProgressTimeout, let since = self.state.withLock({ $0.progressSince }),
                    SuspendingClock.now - since >= noProgressTimeout
                {
                    self.timeout()
                    return
                }
                monitor?.tick()
            }
            state.withLock { $0.watchdog = timer }
            timer.resume()
        }
        for (pipe, captures) in [(standardOutput, true), (standardError, false)] {
            let reader = pipe.fileHandleForReading
            let lineReader = Mutex(LineReader())
            let channel = DispatchIO(type: .stream, fileDescriptor: reader.fileDescriptor, queue: queue) { _ in
                // The file handle owns the descriptor.
                withExtendedLifetime(reader) {}
            }
            channel.setLimit(lowWater: 1)
            // Bounded reads keep pipe back-pressure.
            @Sendable func readNext() {
                let received = Mutex(0)
                channel.read(offset: 0, length: Self.readLength, queue: queue) { done, bytes, error in
                    if let bytes, !bytes.isEmpty {
                        if case .output = watchdogReset { self.state.withLock { $0.progressSince = .now } }
                        received.withLock { $0 += bytes.count }
                        var overflowed = false
                        if captures && captureOutput {
                            let fits = capture.withLock { collected in
                                guard bytes.count <= Self.captureLimit - collected.count else { return false }
                                collected.count += bytes.count
                                if self.output == nil {
                                    bytes.enumerateBytes { segment, _, _ in
                                        collected.bytes.append(segment)
                                    }
                                }
                                return true
                            }
                            if fits {
                                self.output?.yield(Data(bytes))
                            } else {
                                overflowed = true
                                self.halt(\.overflowed)
                            }
                        }
                        if !captures {
                            // The terminal cause comes last.
                            diagnostics.withLock { tail in
                                bytes.enumerateBytes { segment, _, _ in
                                    tail.append(segment)
                                }
                            }
                        }
                        if !overflowed && (!captures || self.output == nil) {
                            lineReader.withLock { pending in
                                bytes.enumerateBytes { segment, _, _ in
                                    pending.append(segment) { text in
                                        self.recordLineProgress(
                                            for: text, captures: captures, watchdogReset: watchdogReset)
                                        line(text)
                                    }
                                }
                            }
                        }
                    }
                    guard done else { return }
                    // Only an empty read is end-of-file.
                    if error == 0, received.withLock({ $0 }) > 0 {
                        readNext()
                        return
                    }
                    channel.close()
                    // Halting cancels reads on purpose.
                    if error != 0, error != ECANCELED {
                        self.state.withLock {
                            $0.failure = $0.failure ?? NSError(domain: NSPOSIXErrorDomain, code: Int(error))
                        }
                    }
                    finish()
                }
            }
            let halted = state.withLock {
                $0.channels.append(channel)
                return $0.cancelled || $0.timedOut || $0.overflowed
            }
            if halted { channel.close(flags: .stop) }
            readNext()
        }
    }

    // Match errno suffixes only; never filenames.
    static func classifyExitFailure(diagnostics: String, status: Int32) -> Failure {
        let message = diagnostics.lowercased()
        // Earlier warnings and later advice may mislead.
        let lines = message.split(whereSeparator: \.isNewline)
        let lastError = lines.last { $0.hasPrefix("error:") }
        let reasons = errorLineReasons(in: lastError.map(String.init) ?? diagnostics)
        if reasons.contains(where: { isDiskFullReason($0) }) {
            return .diskFull("There is not enough disk space for this operation")
        }
        if reasons.contains(where: { isPermissionDeniedReason($0) }) {
            return .permissionDenied("The destination or media tool is not accessible")
        }
        let terminal = lastError ?? lines.last { !$0.allSatisfy(\.isWhitespace) } ?? ""
        let galleryStatus: Substring? =
            if terminal.hasPrefix("[download][error] failed to download "), lines.count >= 2 {
                lines[lines.count - 2].prefixMatch(of: #/\[downloader\.http\]\[warning\] '(\d{3}) /#)?.1
            } else { nil }
        let statusCode = terminal.firstMatch(of: #/\bhttp(?: error)?:? (\d{3})\b/#)?.1 ?? galleryStatus
        let reason: String
        if message.contains(PublicNetwork.refusal.lowercased()) {
            reason = privateAddressMessage
        } else if message.contains("will be delegated to ffmpeg") {
            reason = streamOnlyMessage
        } else if ["geo restrict", "geo-restrict", "from your location", "available in your country"].contains(
            where: terminal.contains)
        {
            reason = regionMessage
        } else if terminal.contains("this video is drm protected") {
            reason = "DRM-protected media is unsupported"
        } else if statusCode == "401" || terminal.contains("sign in") || terminal.contains("login")
            || terminal.contains("private video")
        {
            reason = loginMessage
        } else if statusCode == "404" || statusCode == "410" {
            reason = missingMediaMessage
        } else if statusCode == "429" {
            reason = rateLimitMessage
        } else if statusCode == "403" {
            reason = refusedMessage
        } else if terminal.contains("unsupported url") {
            reason = "This website or URL is unsupported"
        } else if terminal.contains(#/fragment \d+ not found/#)
            // Failed fragment workers close the output early.
            || (terminal == "error: write to closed file" && message.contains("giving up after"))
        {
            reason = missingFragmentMessage
        } else if terminal.contains("timed out") || terminal.contains("unable to download")
            || terminal.contains("temporarily unavailable")
        {
            reason = networkMessage
        } else if terminal.contains("requested format") {
            reason = "The selected format or resolution is unavailable"
        } else {
            reason = "Media tool failed (exit \(status))"
        }
        return .exited(status: status, reason: reason)
    }

    private static func errorLineReasons(in diagnostics: String) -> [String] {
        var collected: [String] = []
        for rawLine in diagnostics.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !trimmed.isEmpty else { continue }
            if let lastSeparator = trimmed.range(of: ": ", options: .backwards) {
                let tail = String(trimmed[lastSeparator.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !tail.isEmpty { collected.append(tail) }
                // Handle Python "[Errno N] Message: '/path'" format.
                if !trimmed.hasPrefix("file:"), !trimmed.hasPrefix("/") {
                    let prefix = trimmed[..<lastSeparator.lowerBound]
                    if let previous = prefix.range(of: ": ", options: .backwards) {
                        let candidate = String(prefix[previous.upperBound...]).trimmingCharacters(in: .whitespaces)
                        if candidate.hasPrefix("[errno ") { collected.append(candidate) }
                    } else if prefix.hasPrefix("[errno ") {
                        collected.append(String(prefix))
                    }
                }
            } else {
                collected.append(trimmed)
            }
        }
        return collected
    }

    private static func isDiskFullReason(_ reason: String) -> Bool {
        let normalized = strippingErrnoPrefix(reason)
        return normalized == "no space left on device" || normalized == "no space left"
    }

    private static func isPermissionDeniedReason(_ reason: String) -> Bool {
        let normalized = strippingErrnoPrefix(reason)
        return normalized == "permission denied" || normalized == "operation not permitted"
    }

    private static func strippingErrnoPrefix(_ reason: String) -> String {
        guard reason.hasPrefix("[errno "), let close = reason.firstIndex(of: "]") else { return reason }
        return reason[reason.index(after: close)...].trimmingCharacters(in: .whitespaces)
    }
}
