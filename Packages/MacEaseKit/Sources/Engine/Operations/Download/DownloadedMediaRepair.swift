import CryptoKit
import Foundation
import MenuCatalog
import Synchronization

enum DownloadedMediaRepair {
    private static let emptyNAL = Data([0, 0, 0, 4, 0, 0, 0, 0])

    private enum Repair {
        case aac(Int)
        case h264(Int)
    }

    private static func hash(_ bytes: Data) -> String {
        "SHA256:" + SHA256.hash(data: bytes).hexEncoded
    }

    private static let badAudio = hash(lfePadding)
    private static let goodAudio = hash(stereoPadding)
    private static let emptyVideo = hash(emptyNAL)
    private static let invalid = EngineError.decodeFailed("Media repair changed valid packets or presentation timing")

    private struct PacketScan {
        var hashes: [Int: SHA256] = [:]
        var counts: [Int: Int] = [:]
        var tail: [UInt64] = []
        var foundVideoTail = false
        var hasContent = false
        var failure: (any Error)?

        mutating func append(_ line: String, repair: Repair, original: Bool, reader: FileHandle?) throws {
            var fields = line.split(separator: "|", omittingEmptySubsequences: false)
            guard fields.count >= 3, let stream = Int(fields[1]), stream >= 0 else { throw invalid }
            if fields[0] == "stream" {
                // Overlong lines are discarded by LineReader.
                guard fields.count >= 4, fields.dropFirst(4).allSatisfy(\.isEmpty) else { throw invalid }
                // Chapter tracks can have no packets.
                if fields[2] == "data", fields[3] == "N/A", counts[stream] == nil { return }
                guard let count = Int(fields[3]), counts.removeValue(forKey: stream) == count
                else { throw invalid }
                return
            }
            guard fields[0] == "packet", fields.count >= 8,
                let size = Int(fields[5]), size >= 0, let position = UInt64(fields[6]),
                fields[7].hasPrefix("SHA256:"), fields[7].utf8.count == 71
            else { throw invalid }
            counts[stream, default: 0] += 1
            let group: Int
            switch repair {
            case .aac(let index):
                group = 0
                if original, stream == index {
                    if fields[7] == badAudio {
                        guard hasContent, tail.count < 4, size == lfePadding.count else { throw invalid }
                        tail.append(position)
                        fields[7] = goodAudio[...]
                    } else {
                        guard tail.isEmpty else { throw invalid }
                        hasContent = true
                    }
                }
            case .h264(let index):
                // Remuxing may change interleaving and offsets.
                group = stream
                if original, stream == index {
                    if size == emptyNAL.count, fields[7] == emptyVideo, let reader {
                        try reader.seek(toOffset: position)
                        guard try reader.read(upToCount: size) == emptyNAL else { throw invalid }
                        foundVideoTail = true
                        return
                    }
                    guard !foundVideoTail else { throw invalid }
                    hasContent = true
                }
            }
            guard fields[2...4].allSatisfy({ Double($0)?.isFinite == true }),
                fields.count == 8
                    || (fields.count == 13 && fields[8] == "Skip Samples" && fields[9...].allSatisfy { Int($0) != nil })
            else { throw invalid }
            if case .h264 = repair { fields.remove(at: 6) }
            hashes[group, default: SHA256()].update(data: Data((fields.joined(separator: "|") + "\n").utf8))
        }
    }

    private static func packets(in output: URL, tools: MediaDownloadTools, repair: Repair, original: Bool) async throws
        -> (hashes: [Int: SHA256.Digest], positions: [UInt64], videoTail: Bool)
    {
        let scan = Mutex(PacketScan())
        let reader: FileHandle?
        if original, case .h264 = repair {
            reader = try FileHandle(forReadingFrom: output)
        } else {
            reader = nil
        }
        defer { try? reader?.close() }
        _ = try await MediaToolProcess().run(
            executable: tools.ffprobe,
            arguments: [
                "-v", "quiet", "-show_packets", "-count_packets", "-show_data_hash", "sha256", "-show_entries",
                "packet=stream_index,pts_time,dts_time,duration_time,size,pos,data_hash:stream=index,codec_type,nb_read_packets",
                "-of", "compact=p=1:nk=1",
            ] + MediaInputPolicy.input(output), directory: output.deletingLastPathComponent(), tools: tools,
            captureOutput: false, noProgressTimeout: StagedMediaFallback.probeNoProgressTimeout, watchdogReset: .output
        ) { line in
            scan.withLock { current in
                guard current.failure == nil else { return }
                do {
                    try current.append(line, repair: repair, original: original, reader: reader)
                } catch {
                    current.failure = error
                }
            }
        }
        return try scan.withLock { current in
            // Another repair may recognize the tail.
            if original, current.failure as? EngineError == invalid { return ([:], [], false) }
            if let failure = current.failure { throw failure }
            guard current.counts.isEmpty, !current.hashes.isEmpty else { throw invalid }
            return (
                current.hashes.mapValues { $0.finalize() }, current.tail, current.foundVideoTail && current.hasContent
            )
        }
    }

    // LFE+LFE2 silence breaks stereo AAC-LC decoding.
    private static let lfePadding = Data([
        0xa0, 0x98, 0, 0x40, 1, 0x28, 0, 0x64, 0, 0, 3, 0x50, 0, 0, 0x38,
    ])
    // FFmpeg anullsrc=r=48000:cl=stereo, AAC-LC. Pad after ID_END.
    private static let stereoPadding = Data([0x21, 0x10, 0x04, 0x60, 0x8c, 0x1c]) + Data(count: 9)

    static func repairStereoAACTail(
        _ output: URL, audioIndex: Int, tools: MediaDownloadTools, replace: Bool,
        verify: (URL) async throws -> Void
    ) async throws -> Bool {
        guard ["mp4", "m4a"].contains(output.pathExtension.lowercased()) else { return false }
        let repair = Repair.aac(audioIndex)
        let expected = try await packets(in: output, tools: tools, repair: repair, original: true)
        guard !expected.positions.isEmpty else { return false }
        let repaired = output.deletingLastPathComponent().appending(
            path: "repaired-\(UUID().uuidString).\(output.pathExtension)")
        try FileManager.default.copyItem(at: output, to: repaired)
        defer { try? FileManager.default.removeItem(at: repaired) }
        let stamp = try FileStamp(of: repaired, includingIdentity: true)
        let movie = try MediaDownloader.MovieFile(repaired, stamp: stamp, writable: true)
        guard var media = try movie.box("mdat", in: movie.bounds) else { return false }
        for position in expected.positions {
            try Task.checkCancellation()
            // Padding may occupy a separate mdat.
            while position >= media.upperBound {
                guard let next = try movie.box("mdat", in: media.upperBound..<movie.bounds.upperBound) else {
                    return false
                }
                media = next
            }
            guard media.contains(position), UInt64(lfePadding.count) <= media.upperBound - position,
                try movie.read(at: position, count: lfePadding.count) == lfePadding
            else { return false }
            try movie.file.seek(toOffset: position)
            try movie.file.write(contentsOf: stereoPadding)
        }
        try movie.file.close()
        let actual = try await packets(in: repaired, tools: tools, repair: repair, original: false)
        guard expected.hashes == actual.hashes else { throw invalid }
        try await verify(repaired)
        try Task.checkCancellation()
        if replace { _ = try FileManager.default.replaceItemAt(output, withItemAt: repaired) }
        return true
    }

    static func removeEmptyH264Tail(
        _ output: URL, videoIndex: Int, tools: MediaDownloadTools, fastStart: Bool = false,
        verify: (URL) async throws -> Void
    ) async throws -> Bool {
        guard output.pathExtension.lowercased() == "mp4" else { return false }
        let repair = Repair.h264(videoIndex)
        let expected = try await packets(in: output, tools: tools, repair: repair, original: true)
        guard expected.videoTail else { return false }
        let repaired = output.deletingLastPathComponent().appending(path: "repaired-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: repaired) }
        _ = try await MediaToolProcess().run(
            executable: tools.ffmpeg,
            arguments: [
                "-nostdin", "-v", "error", "-n",
            ] + MediaInputPolicy.input(output) + [
                "-map", "0", "-map_metadata", "0", "-map_chapters", "0",
                "-c", "copy", "-bsf:v:0", "filter_units=remove_types=0", "-progress", "pipe:1",
            ] + (fastStart ? ["-movflags", "+faststart+use_metadata_tags"] : []) + [repaired.path],
            directory: output.deletingLastPathComponent(), tools: tools, captureOutput: false,
            noProgressTimeout: StagedMediaFallback.transcodeNoProgressTimeout,
            watchdogReset: .mediaTime(in: output.deletingLastPathComponent()))
        let replacement = try await packets(in: repaired, tools: tools, repair: repair, original: false)
        guard expected.hashes == replacement.hashes else { throw invalid }
        try await verify(repaired)
        try Task.checkCancellation()
        _ = try FileManager.default.replaceItemAt(output, withItemAt: repaired)
        return true
    }
}
