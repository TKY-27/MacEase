import CoreGraphics
import Foundation
import ImageIO
import MenuCatalog
import UniformTypeIdentifiers

enum ImageJoin {
    private struct Input {
        let stamp: MediaSourceStamp
        let size: CGSize
        let wideGamut: Bool
        let hasGainMap: Bool
        let needsPNG: Bool

        init(_ url: URL) throws {
            stamp = try MediaSourceStamp(url: url)
            let source = try ImageJoin.source(url)
            var budget = FrameMemoryBudget()
            try budget.reserve(source: source, index: 0)
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                let image = CGImageSourceCreateImageAtIndex(
                    source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
                let identifier = CGImageSourceGetType(source),
                let type = UTType(identifier as String)
            else { throw EngineError.decodeFailed(url.lastPathComponent) }
            guard !ImageSDR.hasHDRPixels(image) else { throw EngineError.imageJoinHDR(url.lastPathComponent) }
            hasGainMap = try ImageGainMap.contains(in: source, at: 0)
            guard hasGainMap || !ImageSDR.hasHDRMetadata(CGImageSourceCopyMetadataAtIndex(source, 0, nil)) else {
                throw EngineError.imageJoinHDR(url.lastPathComponent)
            }
            let orientation =
                properties[kCGImagePropertyOrientation] as? UInt32 ?? CGImagePropertyOrientation.up.rawValue
            guard let direction = CGImagePropertyOrientation(rawValue: orientation) else {
                throw EngineError.decodeFailed(url.lastPathComponent)
            }
            size =
                direction.swapsAxes
                ? CGSize(width: image.height, height: image.width) : CGSize(width: image.width, height: image.height)
            wideGamut = image.colorSpace?.isWideGamutRGB == true
            let alpha =
                properties[kCGImagePropertyHasAlpha] as? Bool
                ?? ![.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
            needsPNG =
                alpha
                || !(type.conforms(to: .jpeg) || type.conforms(to: .heic) || type.conforms(to: .heif)
                    || ImageFormat(contentType: type) == .avif)
        }
    }

    private static func source(_ url: URL) throws -> CGImageSource {
        try Task.checkCancellation()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { throw EngineError.decodeFailed(url.lastPathComponent) }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw EngineError.decodeFailed(url.lastPathComponent) }
        guard count == 1 else { throw EngineError.imageJoinSequence(url.lastPathComponent) }
        return source
    }

    static func render(_ urls: [URL], layout: ImageJoinLayout, context: ItemContext) throws -> ItemResult {
        let ordered = ImageExports.filenameOrder(urls)
        guard ordered.count >= OperationID.imageJoin.minimumSelection, let first = ordered.first else {
            throw EngineError.invalidInput(.tooFewFiles(minimum: OperationID.imageJoin.minimumSelection))
        }
        let inputs = try ordered.map { url in try autoreleasepool { try Input(url) } }
        let plan = layout.placement(for: inputs.map(\.size))
        let width = Int(plan.size.width)
        let height = Int(plan.size.height)
        do {
            var budget = FrameMemoryBudget()
            try budget.reserve(width: width, height: height)
            for rectangle in plan.rectangles {
                var drawing = budget
                try drawing.reserve(width: Int(rectangle.width), height: Int(rectangle.height), bytesPerPixel: 8)
            }
        } catch EngineError.invalidInput(.frameMemoryExceeded) {
            throw EngineError.invalidInput(.joinedImageTooLarge)
        }
        let jpegEdgeLimit = 65_500
        let needsPNG = max(width, height) > jpegEdgeLimit || plan.padding || inputs.contains(where: \.needsPNG)
        let format: ImageFormat = needsPNG ? .png : .jpeg
        let spaceName = inputs.contains(where: \.wideGamut) ? CGColorSpace.displayP3 : CGColorSpace.sRGB
        let alpha: CGImageAlphaInfo = format == .png ? .premultipliedLast : .noneSkipLast
        guard let space = CGColorSpace(name: spaceName),
            let canvas = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                bitmapInfo: alpha.rawValue)
        else { throw FrameMemoryBudget.exceeded }
        canvas.interpolationQuality = .high
        for (index, url) in ordered.enumerated() {
            try autoreleasepool {
                let rectangle = plan.rectangles[index]
                let options: [CFString: Any] = [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true,
                    kCGImageSourceThumbnailMaxPixelSize: Int(max(rectangle.width, rectangle.height)),
                    kCGImageSourceShouldCacheImmediately: true,
                ]
                let source = try source(url)
                let stamp = inputs[index].stamp
                let changed = String(localized: "the file changed while it was being processed")
                try stamp.validate(url, message: changed)
                guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
                else { throw EngineError.decodeFailed(url.lastPathComponent) }
                try stamp.validate(url, message: changed)
                canvas.draw(
                    image,
                    in: CGRect(
                        x: rectangle.minX, y: plan.size.height - rectangle.maxY,
                        width: rectangle.width, height: rectangle.height))
            }
            context.progress(Double(index + 1) / Double(ordered.count))
        }
        try Task.checkCancellation()
        let name = first.deletingPathExtension().lastPathComponent + "_joined." + format.fileExtension
        let staged = try context.stagingURL(for: first, name: name)
        guard let storage = canvas.data else { throw EngineError.encodeFailed(name) }
        // ImageIO copies bitmap snapshots during encoding.
        let bytes = Data(
            bytesNoCopy: storage, count: canvas.bytesPerRow * height,
            deallocator: .custom { _, _ in withExtendedLifetime(canvas) {} })
        guard let provider = CGDataProvider(data: bytes as CFData),
            let result = CGImage(
                width: width, height: height, bitsPerComponent: canvas.bitsPerComponent,
                bitsPerPixel: canvas.bitsPerPixel, bytesPerRow: canvas.bytesPerRow, space: space,
                bitmapInfo: canvas.bitmapInfo, provider: provider, decode: nil, shouldInterpolate: false,
                intent: .defaultIntent)
        else { throw EngineError.encodeFailed(name) }
        let quality = context.settings.image.quality(for: format) / ImageEncoder.maximumQuality
        try ImageFiles.write(
            [result], type: format.contentType, to: staged,
            properties: format == .jpeg ? [kCGImageDestinationLossyCompressionQuality: quality] : [:])
        if inputs.contains(where: \.hasGainMap) { context.warn(.imageToneMappedToSDR) }
        return .derived(nextTo: first, outputs: [StagedFile(url: staged, name: name, check: .sdrImage)])
    }
}

extension ImageJoinLayout {
    fileprivate func placement(for sizes: [CGSize]) -> (size: CGSize, rectangles: [CGRect], padding: Bool) {
        let cell = CGSize(width: sizes.map(\.width).min() ?? 0, height: sizes.map(\.height).min() ?? 0)
        let columns = Int(ceil(sqrt(Double(sizes.count))))
        let rows = (sizes.count + columns - 1) / columns
        var output =
            self == .grid ? CGSize(width: CGFloat(columns) * cell.width, height: CGFloat(rows) * cell.height) : .zero
        var padding = self == .grid && columns * rows != sizes.count
        let rectangles = sizes.enumerated().map { index, size in
            let fitWidth = self == .vertical || (self == .grid && cell.width * size.height <= cell.height * size.width)
            let fitted =
                fitWidth
                ? CGSize(width: cell.width, height: max(1, (size.height * cell.width / size.width).rounded()))
                : CGSize(width: max(1, (size.width * cell.height / size.height).rounded()), height: cell.height)
            let origin: CGPoint
            switch self {
            case .vertical:
                origin = CGPoint(x: 0, y: output.height)
                output = CGSize(width: cell.width, height: output.height + fitted.height)
            case .horizontal:
                origin = CGPoint(x: output.width, y: 0)
                output = CGSize(width: output.width + fitted.width, height: cell.height)
            case .grid:
                padding = padding || fitted != cell
                origin = CGPoint(
                    x: CGFloat(index % columns) * cell.width + floor((cell.width - fitted.width) / 2),
                    y: CGFloat(index / columns) * cell.height + floor((cell.height - fitted.height) / 2))
            }
            return CGRect(origin: origin, size: fitted)
        }
        return (output, rectangles, padding)
    }
}
