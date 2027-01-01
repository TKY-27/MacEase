import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Finder never scales background pictures.
enum FinderBackgroundPicture {
    private static let blurRadius: CGFloat = 24
    private static let frostOpacity: CGFloat = 0.45
    private static let quality = 0.9
    private static let pointsPerInch: CGFloat = 72

    enum Failure: Error { case unreadable, unwritable }

    static func centerCrop(of image: CGSize, filling target: CGSize) -> CGRect {
        let scale = max(target.width / image.width, target.height / image.height)
        let size = CGSize(width: target.width / scale, height: target.height / scale)
        return CGRect(
            x: (image.width - size.width) / 2, y: (image.height - size.height) / 2, width: size.width,
            height: size.height)
    }

    static func render(_ source: Data, filling points: CGSize, scale: CGFloat, frosted: Bool) throws -> Data {
        let width = Int((points.width * scale).rounded())
        let height = Int((points.height * scale).rounded())
        guard width > 0, height > 0, let reader = CGImageSourceCreateWithData(source as CFData, nil),
            let image = orientedImage(from: reader, covering: CGSize(width: width, height: height)),
            let space = CGColorSpace(name: CGColorSpace.sRGB),
            let canvas = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw Failure.unreadable }
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        // Finder labels stay black over pictures.
        canvas.setFillColor(.white)
        canvas.fill(bounds)
        let crop = centerCrop(of: CGSize(width: image.width, height: image.height), filling: bounds.size)
        let factor = bounds.width / crop.width
        canvas.interpolationQuality = .high
        canvas.draw(
            image,
            in: CGRect(
                x: -crop.minX * factor, y: -crop.minY * factor, width: CGFloat(image.width) * factor,
                height: CGFloat(image.height) * factor))
        if frosted {
            guard let drawn = canvas.makeImage(),
                let blurred = CIContext().createCGImage(
                    CIImage(cgImage: drawn).clampedToExtent()
                        .applyingGaussianBlur(sigma: blurRadius * scale), from: bounds)
            else { throw Failure.unreadable }
            canvas.draw(blurred, in: bounds)
            canvas.setFillColor(CGColor(gray: 1, alpha: frostOpacity))
            canvas.fill(bounds)
        }
        return try encode(canvas.makeImage(), scale: scale)
    }

    private static func orientedImage(from reader: CGImageSource, covering target: CGSize) -> CGImage? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(reader, 0, nil) as? [CFString: Any],
            let width = properties[kCGImagePropertyPixelWidth] as? CGFloat,
            let height = properties[kCGImagePropertyPixelHeight] as? CGFloat, width > 0, height > 0
        else { return nil }
        let longest = max(width, height)
        // Either orientation must cover the target.
        let needed = max(target.width, target.height) * longest / min(width, height)
        return CGImageSourceCreateThumbnailAtIndex(
            reader, 0,
            [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: min(longest, needed.rounded(.up)),
            ] as CFDictionary)
    }

    // Finder reads the DPI for Retina pictures.
    private static func encode(_ image: CGImage?, scale: CGFloat) throws -> Data {
        let output = NSMutableData()
        guard let image,
            let writer = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { throw Failure.unwritable }
        CGImageDestinationAddImage(
            writer, image,
            [
                kCGImageDestinationLossyCompressionQuality: quality,
                kCGImagePropertyDPIWidth: pointsPerInch * scale,
                kCGImagePropertyDPIHeight: pointsPerInch * scale,
            ] as CFDictionary)
        guard CGImageDestinationFinalize(writer) else { throw Failure.unwritable }
        return output as Data
    }
}
