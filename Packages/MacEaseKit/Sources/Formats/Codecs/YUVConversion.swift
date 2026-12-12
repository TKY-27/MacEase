import Accelerate
import CoreVideo
import Foundation
import simd

public enum YUVMatrix: Sendable {
    case bt601
    case bt709

    /// Luma weights from each standard.
    var weights: (red: Float, blue: Float) {
        switch self {
        case .bt601: (0.299, 0.114)
        case .bt709: (0.2126, 0.0722)
        }
    }
}

/// vImage 4:2:0 conversions; BGRA sides are premultiplied.
struct YUVConverter {
    private static let limitedRange = vImage_YpCbCrPixelRange(
        Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235, CbCrRangeMax: 240, YpMax: 255, YpMin: 0, CbCrMax: 255, CbCrMin: 0)
    private static let fullRange = vImage_YpCbCrPixelRange(
        Yp_bias: 0, CbCr_bias: 128, YpRangeMax: 255, CbCrRangeMax: 255, YpMax: 255, YpMin: 0, CbCrMax: 255, CbCrMin: 0)
    private static let bgraFromARGB: [UInt8] = [3, 2, 1, 0]
    private static let opaque: UInt8 = 255

    private var toBGRA = vImage_YpCbCrToARGB()
    private var fromBGRA = vImage_ARGBToYpCbCr()
    let matrix: YUVMatrix
    let isFullRange: Bool

    init(matrix: YUVMatrix, fullRange: Bool) throws {
        self.matrix = matrix
        isFullRange = fullRange
        let (red, blue) = matrix.weights
        let green = 1 - red - blue
        var decode = vImage_YpCbCrToARGBMatrix(
            Yp: 1, Cr_R: 2 * (1 - red), Cr_G: -2 * red * (1 - red) / green, Cb_G: -2 * blue * (1 - blue) / green,
            Cb_B: 2 * (1 - blue))
        var encode = vImage_ARGBToYpCbCrMatrix(
            R_Yp: red, G_Yp: green, B_Yp: blue, R_Cb: -red / (2 * (1 - blue)), G_Cb: -green / (2 * (1 - blue)),
            B_Cb_R_Cr: 0.5, G_Cr: -green / (2 * (1 - red)), B_Cr: -blue / (2 * (1 - red)))
        var range = fullRange ? Self.fullRange : Self.limitedRange
        let flags = vImage_Flags(kvImageNoFlags)
        var status = vImageConvert_YpCbCrToARGB_GenerateConversion(
            &decode, &range, &toBGRA, kvImage420Yp8_Cb8_Cr8, kvImageARGB8888, flags)
        guard status == kvImageNoError else { throw FormatError.decoderFailure("YUV conversion setup \(status)") }
        status = vImageConvert_ARGBToYpCbCr_GenerateConversion(
            &encode, &range, &fromBGRA, kvImageARGB8888, kvImage420Yp8_Cb8_Cr8, flags)
        guard status == kvImageNoError else { throw FormatError.encoderFailure("YUV conversion setup \(status)") }
    }

    /// `alpha` is a full-range opacity plane.
    func image(from frame: YUVFrame, alpha: [UInt8]?) throws -> CVPixelBuffer {
        let pixelCount =
            try VideoDecoders.checkedFrameBytes(width: frame.width, height: frame.height)
            / VideoDecoders.bgraBytesPerPixel
        guard alpha == nil || alpha?.count == pixelCount else {
            throw FormatError.decoderFailure("alpha plane size differs from color")
        }
        let image = try VideoDecoders.makeImage(width: frame.width, height: frame.height)
        CVPixelBufferLockBaseAddress(image, [])
        defer { CVPixelBufferUnlockBaseAddress(image, []) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { throw FormatError.decoderFailure("pixel buffer") }
        var destination = buffer(
            base, width: frame.width, height: frame.height, rowBytes: CVPixelBufferGetBytesPerRow(image))
        var planes = (frame.luma, frame.blueDifference, frame.redDifference)
        var conversion = toBGRA
        let status = withPlanes(&planes, frame: frame) { y, cb, cr in
            vImageConvert_420Yp8_Cb8_Cr8ToARGB8888(
                &y, &cb, &cr, &destination, &conversion, Self.bgraFromARGB, Self.opaque, vImage_Flags(kvImageNoFlags))
        }
        guard status == kvImageNoError else { throw FormatError.decoderFailure("YUV conversion \(status)") }
        guard let alpha else { return image }
        let alphaStatus = alpha.withUnsafeBytes { raw in
            var alphaBuffer = buffer(
                UnsafeMutableRawPointer(mutating: raw.baseAddress), width: frame.width, height: frame.height,
                rowBytes: frame.width)
            // Channel 3 in BGRA holds alpha.
            return vImageOverwriteChannels_ARGB8888(
                &alphaBuffer, &destination, &destination, 0x1, vImage_Flags(kvImageNoFlags))
        }
        guard alphaStatus == kvImageNoError else { throw FormatError.decoderFailure("alpha overwrite \(alphaStatus)") }
        guard vImagePremultiplyData_RGBA8888(&destination, &destination, vImage_Flags(kvImageNoFlags)) == kvImageNoError
        else { throw FormatError.decoderFailure("premultiply") }
        return image
    }

    /// VP9 wants straight color; opacity as gray.
    func planes(of image: CVPixelBuffer, withAlpha: Bool) throws -> (YUVFrame, YUVFrame?) {
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        let width = CVPixelBufferGetWidth(image)
        let height = CVPixelBufferGetHeight(image)
        let rowBytes = CVPixelBufferGetBytesPerRow(image)
        guard let base = CVPixelBufferGetBaseAddress(image) else { throw FormatError.encoderFailure("pixel buffer") }
        var frame = YUVFrame(
            width: width, height: height, luma: [UInt8](repeating: 0, count: width * height),
            blueDifference: [UInt8](repeating: 0, count: ((width + 1) / 2) * ((height + 1) / 2)),
            redDifference: [UInt8](repeating: 0, count: ((width + 1) / 2) * ((height + 1) / 2)))
        frame.matrix = matrix
        frame.isFullRange = isFullRange
        var conversion = fromBGRA
        var planes = (frame.luma, frame.blueDifference, frame.redDifference)
        var gray: [UInt8]?
        let status: vImage_Error
        if withAlpha {
            var straight = [UInt8](unsafeUninitializedCapacity: rowBytes * height) { buf, initialized in
                memcpy(buf.baseAddress, base, rowBytes * height)
                initialized = rowBytes * height
            }
            var alphaPlane = [UInt8](repeating: 0, count: width * height)
            status = straight.withUnsafeMutableBytes { bytes in
                var source = buffer(bytes.baseAddress, width: width, height: height, rowBytes: rowBytes)
                let extractError = alphaPlane.withUnsafeMutableBytes { alphaBytes in
                    var dst = buffer(alphaBytes.baseAddress, width: width, height: height, rowBytes: width)
                    return vImageExtractChannel_ARGB8888(&source, &dst, 3, vImage_Flags(kvImageNoFlags))
                }
                guard extractError == kvImageNoError else { return extractError }
                vImageUnpremultiplyData_RGBA8888(&source, &source, vImage_Flags(kvImageNoFlags))
                return withPlanes(&planes, frame: frame) { y, cb, cr in
                    vImageConvert_ARGB8888To420Yp8_Cb8_Cr8(
                        &source, &y, &cb, &cr, &conversion, Self.bgraFromARGB, vImage_Flags(kvImageNoFlags))
                }
            }
            gray = alphaPlane
        } else {
            var source = buffer(base, width: width, height: height, rowBytes: rowBytes)
            status = withPlanes(&planes, frame: frame) { y, cb, cr in
                vImageConvert_ARGB8888To420Yp8_Cb8_Cr8(
                    &source, &y, &cb, &cr, &conversion, Self.bgraFromARGB, vImage_Flags(kvImageNoFlags))
            }
        }
        guard status == kvImageNoError else { throw FormatError.encoderFailure("YUV conversion \(status)") }
        (frame.luma, frame.blueDifference, frame.redDifference) = planes
        return (frame, gray.map { YUVFrame(gray: $0, width: width, height: height) })
    }

    private func buffer(_ data: UnsafeMutableRawPointer?, width: Int, height: Int, rowBytes: Int) -> vImage_Buffer {
        vImage_Buffer(data: data, height: vImagePixelCount(height), width: vImagePixelCount(width), rowBytes: rowBytes)
    }

    private func withPlanes(
        _ planes: inout ([UInt8], [UInt8], [UInt8]), frame: YUVFrame,
        _ body: (inout vImage_Buffer, inout vImage_Buffer, inout vImage_Buffer) -> vImage_Error
    ) -> vImage_Error {
        planes.0.withUnsafeMutableBytes { luma in
            planes.1.withUnsafeMutableBytes { blue in
                planes.2.withUnsafeMutableBytes { red in
                    var y = buffer(luma.baseAddress, width: frame.width, height: frame.height, rowBytes: frame.width)
                    var cb = buffer(
                        blue.baseAddress, width: frame.chromaWidth, height: frame.chromaHeight,
                        rowBytes: frame.chromaWidth)
                    var cr = buffer(
                        red.baseAddress, width: frame.chromaWidth, height: frame.chromaHeight,
                        rowBytes: frame.chromaWidth)
                    return body(&y, &cb, &cr)
                }
            }
        }
    }

    /// Narrows high bit depths to 8 bits.
    static func copyPlane(
        _ base: UnsafeRawPointer?, stride: Int, columns: Int, rows: Int, bitDepth: Int = 8
    ) throws -> [UInt8] {
        guard let base else { throw FormatError.decoderFailure("missing image plane") }
        let count = columns * rows
        if bitDepth == 8 {
            return [UInt8](unsafeUninitializedCapacity: count) { dst, initialized in
                if let out = dst.baseAddress {
                    if stride == columns {
                        memcpy(out, base, count)
                    } else {
                        for row in 0..<rows {
                            memcpy(out + row * columns, base.advanced(by: row * stride), columns)
                        }
                    }
                }
                initialized = count
            }
        }
        let shift = bitDepth - 8
        return [UInt8](unsafeUninitializedCapacity: count) { dst, initialized in
            if let out = dst.baseAddress {
                for row in 0..<rows {
                    let line = base.advanced(by: row * stride)
                    let outRow = out + row * columns
                    var col = 0
                    while col + 8 <= columns {
                        var words = SIMD8<UInt16>.zero
                        withUnsafeMutableBytes(of: &words) {
                            _ = memcpy($0.baseAddress, line.advanced(by: col * 2), 16)
                        }
                        var narrowed = SIMD8<UInt8>(truncatingIfNeeded: words &>> UInt16(shift))
                        withUnsafeBytes(of: &narrowed) { _ = memcpy(outRow + col, $0.baseAddress, 8) }
                        col += 8
                    }
                    while col < columns {
                        outRow[col] = UInt8(
                            truncatingIfNeeded: line.loadUnaligned(fromByteOffset: col * 2, as: UInt16.self) >> shift)
                        col += 1
                    }
                }
            }
            initialized = count
        }
    }
}
