import CoreGraphics
import Formats
import Foundation
import SwiftUI

/// Frames a screenshot on a padded, shadowed backdrop.
enum ImageBackdrop {
    /// Fractions of the long edge.
    private static let paddingRatio = 0.08
    private static let cornerRadiusRatio = 0.015
    private static let shadowBlurRatio = 0.035
    private static let shadowDropRatio = 0.01
    private static let shadowOpacity = 0.3

    static func render(_ url: URL, _ style: BackdropStyle, context: ItemContext) async throws -> ItemResult {
        let loaded = try await ImageDocument.load(url)
        guard !loaded.isAnimated, !loaded.isMultiPage else { throw EngineError.imageSequenceUnsupported }
        let document = try ImageOutput.prepared(loaded, as: .png, context: context, derived: true)
        let output = try autoreleasepool { try framed(document.first, style) }
        var options = EncodeOptions(quality: ImageEncoder.maximumQuality)
        options.pixelsPerInch = document.pixelsPerInch
        let name = url.deletingPathExtension().lastPathComponent + "_backdrop.png"
        let staged = try context.stagingURL(for: url, name: name)
        try ImageEncoder.encode([ImageFrame(image: output, duration: 0)], as: .png, options: options).write(to: staged)
        let check: OutputCheck = document.toneMapsHDR ? .sdrImage : .image
        return .derived(nextTo: url, outputs: [StagedFile(url: staged, name: name, check: check)])
    }

    private static func framed(_ image: CGImage, _ style: BackdropStyle) throws -> CGImage {
        let longEdge = Double(max(image.width, image.height))
        let padding = Int((longEdge * paddingRatio).rounded())
        let width = image.width + 2 * padding
        let height = image.height + 2 * padding
        let frame = CGRect(x: padding, y: padding, width: image.width, height: image.height)
        let corners = RoundedRectangle(cornerRadius: longEdge * cornerRadiusRatio, style: .continuous)
        let (top, bottom) = style.colors
        guard
            let gradient = CGGradient(
                colorsSpace: PixelBuffer.sRGB, colors: [ImagePixels.color(top), ImagePixels.color(bottom)] as CFArray,
                locations: nil)
        else { throw EngineError.encodeFailed("backdrop gradient") }
        return try ImagePixels.draw(width: width, height: height, like: image, fill: nil) { context in
            context.drawLinearGradient(
                gradient, start: CGPoint(x: 0, y: height), end: CGPoint(x: width, y: 0),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            context.setShadow(
                offset: CGSize(width: 0, height: -longEdge * shadowDropRatio), blur: longEdge * shadowBlurRatio,
                color: CGColor(gray: 0, alpha: shadowOpacity))
            // The clipped image casts one shadow.
            context.beginTransparencyLayer(auxiliaryInfo: nil)
            context.addPath(corners.path(in: frame).cgPath)
            context.clip()
            context.draw(image, in: frame)
            context.endTransparencyLayer()
        }
    }
}

extension BackdropStyle {
    /// Diagonal from top left to bottom right.
    var colors: (top: RGBColor, bottom: RGBColor) {
        switch self {
        case .light: (RGBColor(red: 0xF4, green: 0xF4, blue: 0xF6), RGBColor(red: 0xE4, green: 0xE5, blue: 0xEA))
        case .dark: (RGBColor(red: 0x2A, green: 0x2B, blue: 0x30), RGBColor(red: 0x14, green: 0x15, blue: 0x18))
        case .blue: (RGBColor(red: 0xDD, green: 0xE5, blue: 0xEF), RGBColor(red: 0xB7, green: 0xC5, blue: 0xD8))
        case .sand: (RGBColor(red: 0xF2, green: 0xE9, blue: 0xDF), RGBColor(red: 0xDE, green: 0xCB, blue: 0xB8))
        }
    }
}
