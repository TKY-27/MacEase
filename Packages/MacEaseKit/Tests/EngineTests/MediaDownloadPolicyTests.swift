import Foundation
import Testing

@testable import Engine

/// Pinned tools, run offline.
@Suite struct MediaDownloadPolicyTests {
    static func pinnedTools() throws -> MediaDownloadTools {
        let root = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try MediaDownloadTools(directory: root.appending(path: "Vendor/build/media-tools/bin"))
    }

    static func python(_ code: String, _ arguments: [String] = [], tools: MediaDownloadTools) async throws -> String {
        let folder = try TestVolume.makeFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let result = try await MediaToolProcess().run(
            executable: tools.python, arguments: ["-I", "-B", "-c", code] + arguments, directory: folder,
            tools: tools)
        return String(decoding: result.stdout, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @Test func pinnedYTDLPNeverFakesAGeographicOrigin() async throws {
        let tools = try Self.pinnedTools()
        let options = Array(MediaDownloader.toolArguments(tools).drop { $0 != "--ignore-config" })
        let parsed = try await Self.python(
            "import sys, yt_dlp; print(yt_dlp.parse_options(sys.argv[1:]).ydl_opts['geo_bypass'])", options,
            tools: tools)
        #expect(parsed == "False")
    }
}
