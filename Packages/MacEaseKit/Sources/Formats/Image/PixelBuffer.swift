import Accelerate
import CoreGraphics
import Foundation
import simd

/// 8-bit RGBA with straight alpha, in `colorSpace`.
public struct PixelBuffer: Sendable {
    public let width: Int
    public let height: Int
    public var rgba: [UInt8]
    public let colorSpace: CGColorSpace

    public init(width: Int, height: Int, rgba: [UInt8], colorSpace: CGColorSpace = PixelBuffer.sRGB) {
        precondition(rgba.count == width * height * 4, "RGBA length must match the dimensions")
        self.width = width
        self.height = height
        self.rgba = rgba
        self.colorSpace = colorSpace
    }

    // The named sRGB space always exists.
    public static let sRGB: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    public var pixelCount: Int { width * height }

    public var isOpaque: Bool {
        rgba.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            let count = raw.count / 4
            let words = base.assumingMemoryBound(to: UInt32.self)
            let alphaMask: UInt32 = 0xFF00_0000
            let vectorMask = SIMD4<UInt32>(repeating: alphaMask)
            var index = 0
            while index + 16 <= count {
                let a = words.advanced(by: index).withMemoryRebound(to: SIMD4<UInt32>.self, capacity: 4) {
                    $0[0] & $0[1] & $0[2] & $0[3]
                }
                if (a & vectorMask) != vectorMask { return false }
                index += 16
            }
            while index < count {
                if (words[index] & alphaMask) != alphaMask { return false }
                index += 1
            }
            return true
        }
    }

    /// Reads 8-bit images byte-exactly; draws anything else.
    public init(cgImage image: CGImage) throws {
        if let exact = PixelBuffer(exactly: image) {
            self = exact
        } else {
            try self.init(drawing: image, colorSpace: Self.workingSpace(of: image))
        }
    }

    /// `nil` unless readable losslessly.
    public init?(exactly image: CGImage) {
        guard let exact = Self.exactPixels(of: image) else { return nil }
        self.init(width: image.width, height: image.height, rgba: exact, colorSpace: Self.workingSpace(of: image))
    }

    public init?(opaquePremultiplied image: CGImage, cancelled: (() -> Bool)? = nil) throws {
        if cancelled?() == true { throw CancellationError() }
        guard image.bitsPerComponent == 8, image.bitsPerPixel == 32,
            image.colorSpace?.model == .rgb, !image.bitmapInfo.contains(.floatComponents), image.decode == nil
        else { return nil }
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        guard order == [] || order == .byteOrder32Big || order == .byteOrderDefault else { return nil }
        let alphaFirst: Bool
        switch image.alphaInfo {
        case .premultipliedLast: alphaFirst = false
        case .premultipliedFirst: alphaFirst = true
        default: return nil
        }
        let (pixelRowBytes, rowOverflow) = image.width.multipliedReportingOverflow(by: 4)
        let (providerBytes, providerOverflow) = image.bytesPerRow.multipliedReportingOverflow(by: image.height)
        guard !rowOverflow, !providerOverflow, image.bytesPerRow >= pixelRowBytes,
            let provider = image.dataProvider?.data, CFDataGetLength(provider) >= providerBytes,
            let bytes = CFDataGetBytePtr(provider)
        else { return nil }
        let alphaMask: UInt32 = alphaFirst ? 0x0000_00FF : 0xFF00_0000
        let vectorMask = SIMD4<UInt32>(repeating: alphaMask)
        let width = image.width
        let height = image.height
        let stride = image.bytesPerRow
        let copied: [UInt8]? = try withExtendedLifetime(provider) {
            for y in 0..<height {
                if cancelled?() == true { throw CancellationError() }
                let row = UnsafeRawPointer(bytes.advanced(by: y * stride))
                let words = row.assumingMemoryBound(to: UInt32.self)
                var x = 0
                while x + 4 <= width {
                    let v = SIMD4<UInt32>(words[x], words[x + 1], words[x + 2], words[x + 3])
                    if (v & vectorMask) != vectorMask { return nil }
                    x += 4
                }
                while x < width {
                    if (words[x] & alphaMask) != alphaMask { return nil }
                    x += 1
                }
            }
            let pixels = try [UInt8](unsafeUninitializedCapacity: width * height * 4) { buffer, initialized in
                guard let dstOrigin = buffer.baseAddress else { return }
                if cancelled == nil {
                    if !alphaFirst && stride == pixelRowBytes {
                        _ = memcpy(dstOrigin, bytes, pixelRowBytes * height)
                    } else if !alphaFirst {
                        for y in 0..<height {
                            _ = memcpy(dstOrigin.advanced(by: y * pixelRowBytes), bytes + y * stride, pixelRowBytes)
                        }
                    } else {
                        var src = vImage_Buffer(
                            data: UnsafeMutableRawPointer(mutating: bytes), height: vImagePixelCount(height),
                            width: vImagePixelCount(width), rowBytes: stride)
                        var dst = vImage_Buffer(
                            data: dstOrigin, height: vImagePixelCount(height),
                            width: vImagePixelCount(width), rowBytes: pixelRowBytes)
                        let map: [UInt8] = [1, 2, 3, 0]
                        vImagePermuteChannels_ARGB8888(&src, &dst, map, vImage_Flags(kvImageNoFlags))
                    }
                } else {
                    for y in 0..<height {
                        if cancelled?() == true { throw CancellationError() }
                        let dstRow = dstOrigin.advanced(by: y * pixelRowBytes)
                        let srcRow = bytes.advanced(by: y * stride)
                        if !alphaFirst {
                            _ = memcpy(dstRow, srcRow, pixelRowBytes)
                        } else {
                            var src = vImage_Buffer(
                                data: UnsafeMutableRawPointer(mutating: srcRow), height: 1,
                                width: vImagePixelCount(width), rowBytes: stride)
                            var dst = vImage_Buffer(
                                data: dstRow, height: 1,
                                width: vImagePixelCount(width), rowBytes: pixelRowBytes)
                            let map: [UInt8] = [1, 2, 3, 0]
                            vImagePermuteChannels_ARGB8888(&src, &dst, map, vImage_Flags(kvImageNoFlags))
                        }
                    }
                }
                initialized = width * height * 4
            }
            return pixels
        }
        guard let pixels = copied else { return nil }
        self.init(width: width, height: height, rgba: pixels, colorSpace: Self.workingSpace(of: image))
    }

    private static func workingSpace(of image: CGImage) -> CGColorSpace {
        image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? sRGB
    }

    private init(drawing image: CGImage, colorSpace: CGColorSpace) throws {
        let width = image.width
        let height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard
                let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                )
            else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { throw FormatError.corrupt("cannot draw image") }
        pixels.withUnsafeMutableBytes { buffer in
            var imageBuffer = vImage_Buffer(
                data: buffer.baseAddress, height: vImagePixelCount(height),
                width: vImagePixelCount(width), rowBytes: width * 4)
            vImageUnpremultiplyData_RGBA8888(&imageBuffer, &imageBuffer, vImage_Flags(kvImageNoFlags))
        }
        self.init(width: width, height: height, rgba: pixels, colorSpace: colorSpace)
    }

    public static func canReadExactly(_ image: CGImage) -> Bool {
        guard image.bitsPerComponent == 8, image.dataProvider != nil else { return false }
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        guard order == [] || order == .byteOrder32Big || order == .byteOrderDefault else { return false }
        return switch (image.colorSpace?.model, image.bitsPerPixel / 8, image.alphaInfo) {
        case (.rgb, 4, .last), (.rgb, 4, .noneSkipLast), (.rgb, 4, .first), (.rgb, 4, .noneSkipFirst),
            (.rgb, 3, .none), (.monochrome, 1, .none), (.monochrome, 2, .last):
            true
        default: false
        }
    }

    private static func exactPixels(of image: CGImage) -> [UInt8]? {
        guard canReadExactly(image), let data = image.dataProvider?.data,
            let bytes = CFDataGetBytePtr(data)
        else { return nil }
        let alpha = image.alphaInfo
        let model = image.colorSpace?.model
        let components = image.bitsPerPixel / 8
        let stride = image.bytesPerRow
        let width = image.width
        let height = image.height
        let dstRowBytes = width * 4
        return withExtendedLifetime(data) {
            let pixels = [UInt8](unsafeUninitializedCapacity: dstRowBytes * height) { buffer, initialized in
                guard let dstBase = buffer.baseAddress else {
                    initialized = 0
                    return
                }
                switch (model, components, alpha) {
                case (.rgb, 4, .last):
                    if stride == dstRowBytes {
                        memcpy(dstBase, bytes, dstRowBytes * height)
                    } else {
                        for y in 0..<height {
                            memcpy(dstBase + y * dstRowBytes, bytes + y * stride, dstRowBytes)
                        }
                    }
                case (.rgb, 4, .noneSkipLast):
                    if stride == dstRowBytes {
                        memcpy(dstBase, bytes, dstRowBytes * height)
                    } else {
                        for y in 0..<height {
                            memcpy(dstBase + y * dstRowBytes, bytes + y * stride, dstRowBytes)
                        }
                    }
                    fillOpaqueAlpha(dstBase, pixelCount: width * height)
                case (.rgb, 4, .first), (.rgb, 4, .noneSkipFirst):
                    var src = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: bytes), height: vImagePixelCount(height),
                        width: vImagePixelCount(width), rowBytes: stride)
                    var dst = vImage_Buffer(
                        data: dstBase, height: vImagePixelCount(height),
                        width: vImagePixelCount(width), rowBytes: dstRowBytes)
                    let map: [UInt8] = [1, 2, 3, 0]
                    vImagePermuteChannels_ARGB8888(&src, &dst, map, vImage_Flags(kvImageNoFlags))
                    if alpha == .noneSkipFirst { fillOpaqueAlpha(dstBase, pixelCount: width * height) }
                case (.rgb, 3, .none):
                    var src = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: bytes), height: vImagePixelCount(height),
                        width: vImagePixelCount(width), rowBytes: stride)
                    var dst = vImage_Buffer(
                        data: dstBase, height: vImagePixelCount(height),
                        width: vImagePixelCount(width), rowBytes: dstRowBytes)
                    vImageConvert_RGB888toRGBA8888(&src, nil, 255, &dst, false, vImage_Flags(kvImageNoFlags))
                case (.monochrome, 1, .none):
                    for y in 0..<height {
                        let row = bytes + y * stride
                        let out = dstBase + y * dstRowBytes
                        for x in 0..<width {
                            let gray = row[x]
                            let target = x * 4
                            out[target] = gray
                            out[target + 1] = gray
                            out[target + 2] = gray
                            out[target + 3] = 255
                        }
                    }
                case (.monochrome, 2, .last):
                    for y in 0..<height {
                        let row = bytes + y * stride
                        let out = dstBase + y * dstRowBytes
                        for x in 0..<width {
                            let gray = row[x * 2]
                            let target = x * 4
                            out[target] = gray
                            out[target + 1] = gray
                            out[target + 2] = gray
                            out[target + 3] = row[x * 2 + 1]
                        }
                    }
                default:
                    initialized = 0
                    return
                }
                initialized = dstRowBytes * height
            }
            return pixels.count == dstRowBytes * height ? pixels : nil
        }
    }

    @inline(__always)
    private static func fillOpaqueAlpha(_ base: UnsafeMutablePointer<UInt8>, pixelCount: Int) {
        let mask = SIMD4<UInt32>(repeating: 0xFF00_0000)
        base.withMemoryRebound(to: UInt32.self, capacity: pixelCount) { words in
            var index = 0
            while index + 4 <= pixelCount {
                words.advanced(by: index).withMemoryRebound(to: SIMD4<UInt32>.self, capacity: 1) {
                    $0.pointee |= mask
                }
                index += 4
            }
            while index < pixelCount {
                words[index] |= 0xFF00_0000
                index += 1
            }
        }
    }

    public func makeCGImage() throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(rgba) as CFData),
            let image = CGImage(
                width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
            )
        else { throw FormatError.encoderFailure("cannot create image") }
        return image
    }
}
