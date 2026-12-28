import CoreGraphics
import Foundation

enum MaskedOutput {
    /// Narrowest first, with system profiles.
    private static var colorSpaces: [CFString] {
        [CGColorSpace.sRGB, CGColorSpace.displayP3, CGColorSpace.adobeRGB1998]
    }

    /// Profiles equal to these hold nothing foreign.
    private static var systemSpaces: [CFString] {
        colorSpaces + [
            CGColorSpace.linearSRGB, CGColorSpace.extendedSRGB, CGColorSpace.extendedLinearSRGB,
            CGColorSpace.linearDisplayP3, CGColorSpace.extendedDisplayP3, CGColorSpace.extendedLinearDisplayP3,
            CGColorSpace.genericGrayGamma2_2, CGColorSpace.linearGray, CGColorSpace.extendedGray,
            CGColorSpace.itur_709, CGColorSpace.itur_2020,
        ]
    }

    /// Replaces profiles the system did not make.
    static func colorSpace(replacing source: CGColorSpace?) throws -> CGColorSpace? {
        guard let source, let profile = source.copyICCData() as Data?,
            !systemSpaces.contains(where: { CGColorSpace(name: $0)?.copyICCData() as Data? == profile })
        else { return nil }
        var name = CGColorSpace.sRGB
        // Other models render as sRGB anyway.
        if source.model == .rgb, let primaries = chromaticities(of: source) {
            name =
                colorSpaces.first { candidate in
                    guard let space = CGColorSpace(name: candidate), let corners = chromaticities(of: space) else {
                        return false
                    }
                    return primaries.allSatisfy { contains(corners, $0) }
                } ?? CGColorSpace.displayP3
        }
        guard let space = CGColorSpace(name: name) else { throw EngineError.encodeFailed("masked colour space") }
        return space
    }

    private static func chromaticities(of space: CGColorSpace) -> [SIMD2<Double>]? {
        guard let xyz = CGColorSpace(name: CGColorSpace.genericXYZ) else { return nil }
        let primaries: [[CGFloat]] = [[1, 0, 0, 1], [0, 1, 0, 1], [0, 0, 1, 1]]
        let corners = primaries.compactMap { primary -> SIMD2<Double>? in
            guard
                let components = CGColor(colorSpace: space, components: primary)?
                    .converted(to: xyz, intent: .relativeColorimetric, options: nil)?.components,
                components.count >= 3, components[0] + components[1] + components[2] > 0
            else { return nil }
            let sum = components[0] + components[1] + components[2]
            return SIMD2(Double(components[0] / sum), Double(components[1] / sum))
        }
        return corners.count == 3 ? corners : nil
    }

    /// Point in triangle, allowing profile rounding.
    private static func contains(_ corners: [SIMD2<Double>], _ point: SIMD2<Double>) -> Bool {
        let tolerance = 0.002
        func side(_ start: SIMD2<Double>, _ end: SIMD2<Double>) -> Double {
            let edge = end - start
            let offset = point - start
            return (edge.x * offset.y - edge.y * offset.x) / (edge.x * edge.x + edge.y * edge.y).squareRoot()
        }
        let sides = [side(corners[0], corners[1]), side(corners[1], corners[2]), side(corners[2], corners[0])]
        return sides.allSatisfy { $0 >= -tolerance } || sides.allSatisfy { $0 <= tolerance }
    }

    static func hides(_ overlays: some Sequence<EditOverlay>) -> Bool {
        overlays.contains { !$0.isAnnotation }
    }
}

extension StagedFile {
    var hidingSourceContent: StagedFile {
        StagedFile(url: url, name: name, check: check, hidesSourceContent: true)
    }
}

extension ItemResult {
    /// Commits without the source's file metadata.
    var hidingSourceContent: ItemResult {
        switch self {
        case .replace(let original, let output):
            .replace(original: original, output: output.hidingSourceContent)
        case .derived(let original, let outputs):
            .derived(nextTo: original, outputs: outputs.map(\.hidingSourceContent))
        case .groupedDerived(let destination, let sources, let output):
            .groupedDerived(destination: destination, sources: sources, output: output.hidingSourceContent)
        case .created(let directory, let outputs):
            .created(in: directory, outputs: outputs.map(\.hidingSourceContent))
        case .exported(let source, let stamp, let destination, let outputs, let preservingAttributes):
            .exported(
                from: source, stamp: stamp, to: destination, outputs: outputs.map(\.hidingSourceContent),
                preservingAttributes: preservingAttributes)
        // No staged output to mark.
        case .organize, .hatchExtraction, .rename, .sequentialRename, .text, .trash, .trashDuplicates, .skipped:
            self
        }
    }
}
