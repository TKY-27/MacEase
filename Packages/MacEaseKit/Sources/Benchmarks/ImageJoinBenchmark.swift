import Foundation
import ImageIO

func benchmarkImageJoin() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "MacEaseJoin-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    do {
        let count = 20
        let landscape = folder.appending(path: "frame0.heic")
        let portrait = folder.appending(path: "frame1.heic")
        try autoreleasepool {
            try writePhoto(to: landscape)
            try writePhoto(to: portrait, width: Targets.photoHeight, height: Targets.photoWidth)
        }
        var inputs = [landscape, portrait]
        for index in 2..<count {
            let url = folder.appending(path: "frame\(index).heic")
            try FileManager.default.copyItem(at: index.isMultiple(of: 2) ? landscape : portrait, to: url)
            inputs.append(url)
        }
        let start = ContinuousClock.now
        let outputs = try await run(.imageJoin, preset: "vertical", on: inputs)
        let seconds = (ContinuousClock.now - start) / .seconds(1)
        guard let output = outputs.first, outputs.count == 1,
            let source = CGImageSourceCreateWithURL(output as CFURL, nil),
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            properties[kCGImagePropertyPixelWidth] as? Int == 3000,
            properties[kCGImagePropertyPixelHeight] as? Int == 62_500
        else { throw BenchError(description: "Unexpected joined image dimensions") }
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0 else { throw POSIXError(.EIO) }
        print(
            String(format: "20 × 12 MP, vertical, 3000 × 62500: %.3f s, peak RSS %lld bytes", seconds, usage.ru_maxrss))
    } catch {
        try FileManager.default.removeItem(at: folder)
        throw error
    }
    try FileManager.default.removeItem(at: folder)
}
