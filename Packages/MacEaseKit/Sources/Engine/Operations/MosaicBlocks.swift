import CoreImage

/// Core Image has no exact block mean.
final class MosaicBlocks: CIImageProcessorKernel {
    private static let regionKey = "region"
    private static let originKey = "origin"
    private static let blockKey = "block"

    /// Blocks start at `origin`; negative steps descend.
    static func apply(to image: CIImage, region: CGRect, origin: CGPoint, block: CGVector) throws -> CIImage {
        try apply(
            withExtent: region, inputs: [image.cropped(to: region)],
            arguments: [
                regionKey: CIVector(cgRect: region), originKey: CIVector(cgPoint: origin),
                blockKey: CIVector(x: block.dx, y: block.dy),
            ])
    }

    override class var outputFormat: CIFormat { .RGBAh }

    override class func formatForInput(at input: Int32) -> CIFormat { .RGBAh }

    override class func roi(forInput input: Int32, arguments: [String: Any]?, outputRect: CGRect) -> CGRect {
        guard let (region, _, block) = settings(arguments) else { return outputRect }
        return outputRect.insetBy(dx: -ceil(abs(block.dx)) - 1, dy: -ceil(abs(block.dy)) - 1).intersection(region)
    }

    override class func process(
        with inputs: [CIImageProcessorInput]?, arguments: [String: Any]?, output: CIImageProcessorOutput
    ) throws {
        guard let input = inputs?.first, let (region, origin, block) = settings(arguments) else {
            throw EngineError.encodeFailed("mosaic")
        }
        func blocks(
            _ start: CGFloat, _ count: CGFloat, from low: CGFloat, to high: CGFloat, origin: CGFloat, step: CGFloat
        )
            -> [Int?]
        {
            (0..<Int(count)).map { offset in
                let pixel = start + CGFloat(offset)
                guard pixel >= low, pixel < high else { return nil }
                return Int(floor((pixel + 0.5 - origin) / step))
            }
        }
        // Buffers store the top row first.
        func rows(_ rect: CGRect) -> [Int?] {
            blocks(rect.minY, rect.height, from: region.minY, to: region.maxY, origin: origin.y, step: block.dy)
                .reversed()
        }
        func columns(_ rect: CGRect) -> [Int?] {
            blocks(rect.minX, rect.width, from: region.minX, to: region.maxX, origin: origin.x, step: block.dx)
        }
        let outputRows = rows(output.region).compactMap(\.self)
        let outputColumns = columns(output.region).compactMap(\.self)
        guard let firstRow = outputRows.min(), let lastRow = outputRows.max(),
            let firstColumn = outputColumns.min(), let lastColumn = outputColumns.max()
        else { return }
        // Offsets into `sums`; -1 skips the pixel.
        func local(_ blocks: [Int?], first: Int, last: Int, stride: Int) -> [Int] {
            blocks.map { block in block.flatMap { (first...last).contains($0) ? ($0 - first) * stride : nil } ?? -1 }
        }
        let width = lastColumn - firstColumn + 1
        let inputRows = local(rows(input.region), first: firstRow, last: lastRow, stride: width)
        let inputColumns = local(columns(input.region), first: firstColumn, last: lastColumn, stride: 1)
        var sums = [SIMD4<Double>](repeating: .zero, count: width * (lastRow - firstRow + 1))
        var counts = [Double](repeating: 0, count: sums.count)
        // Whole runs keep the inner loop branch-free.
        var runs: [(pixels: Range<Int>, column: Int)] = []
        for (pixel, column) in inputColumns.enumerated() where column >= 0 {
            if let last = runs.last, last.column == column, last.pixels.upperBound == pixel {
                runs[runs.count - 1].pixels = last.pixels.lowerBound..<pixel + 1
            } else {
                runs.append((pixel..<pixel + 1, column))
            }
        }
        for (line, row) in inputRows.enumerated() where row >= 0 {
            let pixels = input.baseAddress.advanced(by: line * input.bytesPerRow)
            for run in runs {
                var total = SIMD4<Double>.zero
                for pixel in run.pixels {
                    let value = pixels.loadUnaligned(fromByteOffset: pixel * 8, as: SIMD4<Float16>.self)
                    total += SIMD4<Double>(SIMD4<Float>(value))
                }
                sums[row + run.column] += total
                counts[row + run.column] += Double(run.pixels.count)
            }
        }
        let means = zip(sums, counts).map { SIMD4<Float16>($0 / $1) }
        let outputRowOffsets = local(rows(output.region), first: firstRow, last: lastRow, stride: width)
        let outputColumnOffsets = local(columns(output.region), first: firstColumn, last: lastColumn, stride: 1)
        // Pixels outside the region stay transparent.
        for (line, row) in outputRowOffsets.enumerated() {
            let pixels = output.baseAddress.advanced(by: line * output.bytesPerRow)
            for (pixel, column) in outputColumnOffsets.enumerated() {
                let value = row < 0 || column < 0 ? .zero : means[row + column]
                pixels.storeBytes(of: value, toByteOffset: pixel * 8, as: SIMD4<Float16>.self)
            }
        }
    }

    private static func settings(_ arguments: [String: Any]?) -> (CGRect, CGPoint, CGVector)? {
        guard let region = arguments?[regionKey] as? CIVector, let origin = arguments?[originKey] as? CIVector,
            let block = arguments?[blockKey] as? CIVector, block.x != 0, block.y != 0
        else { return nil }
        return (region.cgRectValue, origin.cgPointValue, CGVector(dx: block.x, dy: block.y))
    }
}
