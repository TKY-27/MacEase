import CoreImage
import Foundation

extension ImagePixels {
    /// Masks a copy without touching other bytes.
    static func masked(_ source: CGImage, by overlays: [EditOverlay]) throws -> CGImage {
        let extent = CGRect(x: 0, y: 0, width: source.width, height: source.height)
        let regions = try overlays.maskRegions(in: extent, canvas: extent)
        guard !regions.isEmpty else { return source }
        var budget = FrameMemoryBudget()
        try budget.reserve(source)
        // Core Image writes only RGB and gray.
        let base =
            PixelLayout(source) == nil
            ? try draw(width: source.width, height: source.height, like: source, fill: nil) { context in
                context.setBlendMode(.copy)
                context.draw(source, in: extent)
            } : source
        guard let layout = PixelLayout(base), let space = base.colorSpace, let original = base.dataProvider?.data,
            let bytes = CFDataCreateMutableCopy(nil, 0, original),
            CFDataGetLength(bytes) >= base.bytesPerRow * base.height, let pixels = CFDataGetMutableBytePtr(bytes)
        else { throw EngineError.encodeFailed("masked source") }
        try budget.reserve(base)
        let channels = space.model == .monochrome ? 2 : 4
        var masked = try overlays.redacting(CIImage(cgImage: base))
        if !layout.premultiplied { masked = masked.unpremultiplyingAlpha() }
        let renderer = CIContext(options: [.cacheIntermediates: false])
        for region in regions {
            let width = Int(region.pixels.width)
            let renderedPixel = channels * layout.componentBytes
            var rendered = [UInt8](repeating: 0, count: width * Int(region.pixels.height) * renderedPixel)
            // Core Image rounds to the source type.
            renderer.render(
                masked, toBitmap: &rendered, rowBytes: width * renderedPixel, bounds: region.pixels,
                format: layout.format(channels: channels), colorSpace: space)
            rendered.withUnsafeBufferPointer { lines in
                guard let first = lines.baseAddress else { return }
                for (line, row) in (base.height - Int(region.pixels.maxY)..<base.height - Int(region.pixels.minY))
                    .enumerated()
                {
                    layout.store(
                        width, pixels: first + line * width * renderedPixel, channels: channels,
                        into: pixels + row * base.bytesPerRow + Int(region.pixels.minX) * layout.pixelBytes)
                }
            }
        }
        guard let provider = CGDataProvider(data: bytes),
            let image = CGImage(
                width: base.width, height: base.height, bitsPerComponent: base.bitsPerComponent,
                bitsPerPixel: base.bitsPerPixel, bytesPerRow: base.bytesPerRow, space: space,
                bitmapInfo: base.bitmapInfo, provider: provider, decode: nil,
                shouldInterpolate: base.shouldInterpolate, intent: base.renderingIntent)
        else { throw EngineError.encodeFailed("masked source") }
        return image
    }
}

/// How one pixel's components sit in memory.
private struct PixelLayout {
    let componentBytes: Int
    let floats: Bool
    let littleEndian: Bool
    let premultiplied: Bool
    /// Rendered channel for each stored component.
    let order: [Int]
    let pixelBytes: Int

    init?(_ image: CGImage) {
        guard let space = image.colorSpace, [.rgb, .monochrome].contains(space.model), image.decode == nil
        else { return nil }
        let colors = space.numberOfComponents
        let alpha = colors
        let bitmap = image.bitmapInfo
        floats = bitmap.contains(.floatComponents)
        componentBytes = image.bitsPerComponent / 8
        guard image.bitsPerComponent.isMultiple(of: 8), floats ? componentBytes >= 2 : componentBytes <= 2 else {
            return nil
        }
        var logical = Array(0..<colors)
        switch image.alphaInfo {
        case .none: premultiplied = true
        case .premultipliedLast, .noneSkipLast: (logical, premultiplied) = (logical + [alpha], true)
        case .premultipliedFirst, .noneSkipFirst: (logical, premultiplied) = ([alpha] + logical, true)
        case .last: (logical, premultiplied) = (logical + [alpha], false)
        case .first: (logical, premultiplied) = ([alpha] + logical, false)
        default: return nil
        }
        pixelBytes = logical.count * componentBytes
        guard image.bitsPerPixel == pixelBytes * 8 else { return nil }
        let byteOrder = bitmap.intersection(.byteOrderMask)
        switch (componentBytes, byteOrder) {
        case (_, []), (_, .byteOrderDefault):
            littleEndian = false
        case (1, .byteOrder32Little) where pixelBytes == 4, (1, .byteOrder16Little) where pixelBytes == 2:
            // Little-endian words store components reversed.
            logical.reverse()
            littleEndian = false
        case (1, .byteOrder32Big), (2, .byteOrder16Big), (4, .byteOrder32Big):
            littleEndian = false
        case (2, .byteOrder16Little), (4, .byteOrder32Little):
            littleEndian = true
        default:
            return nil
        }
        order = logical
    }

    func format(channels: Int) -> CIFormat {
        switch (componentBytes, floats) {
        case (1, _): channels == 2 ? .LA8 : .RGBA8
        case (2, false): channels == 2 ? .LA16 : .RGBA16
        case (2, true): channels == 2 ? .LAh : .RGBAh
        default: channels == 2 ? .LAf : .RGBAf
        }
    }

    /// Rendered components are native little-endian.
    func store(
        _ count: Int, pixels rendered: UnsafePointer<UInt8>, channels: Int, into target: UnsafeMutablePointer<UInt8>
    ) {
        let renderedPixel = channels * componentBytes
        if renderedPixel == pixelBytes, order == Array(order.indices), littleEndian || componentBytes == 1 {
            target.update(from: rendered, count: count * pixelBytes)
            return
        }
        for pixel in 0..<count {
            let from = rendered + pixel * renderedPixel
            let to = target + pixel * pixelBytes
            for (slot, channel) in order.enumerated() {
                for byte in 0..<componentBytes {
                    to[slot * componentBytes + byte] =
                        from[channel * componentBytes + (littleEndian ? byte : componentBytes - 1 - byte)]
                }
            }
        }
    }
}
