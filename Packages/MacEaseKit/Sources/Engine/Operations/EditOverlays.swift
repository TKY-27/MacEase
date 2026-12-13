import AppKit
import CoreGraphics
import CoreImage
import CoreText
import Formats
import Foundation
import PencilKit

public struct EditPoint: Codable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double = 0, y: Double = 0) {
        self.x = x
        self.y = y
    }

    func validate() throws {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else {
            throw EngineError.invalidInput(.invalidNumericParameter)
        }
    }
}

public enum RedactionStyle: String, Codable, CaseIterable, Sendable {
    case mosaic, blur, solid
}

/// A redaction in source pixels.
struct MaskRegion {
    let pixels: CGRect
    let style: RedactionStyle
    /// The canvas region's minimum corner.
    let origin: CGPoint
    /// Signed block steps along source axes.
    let block: CGVector
    let blurRadius: Double
}

public struct MarkColor: Codable, Hashable, Sendable {
    public static let red = MarkColor(red: 0.95, green: 0.22, blue: 0.20)
    public static let yellow = MarkColor(red: 0.98, green: 0.80, blue: 0.12)
    public static let green = MarkColor(red: 0.18, green: 0.78, blue: 0.35)
    public static let blue = MarkColor(red: 0.14, green: 0.50, blue: 0.98)
    public static let white = MarkColor(red: 1, green: 1, blue: 1)
    public static let black = MarkColor(red: 0, green: 0, blue: 0)

    /// sRGB components in 0...1.
    public var red: Double
    public var green: Double
    public var blue: Double

    public init(red: Double, green: Double, blue: Double) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }

    /// Black or white, whichever contrasts more.
    public var outlineColor: CGColor {
        func linear(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        let luminance = 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
        let contrastWithBlack = (luminance + 0.05) / 0.05
        let contrastWithWhite = 1.05 / (luminance + 0.05)
        return contrastWithBlack >= contrastWithWhite
            ? CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1) : CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
    }

    func validate() throws {
        guard [red, green, blue].allSatisfy({ $0.isFinite && (0...1).contains($0) }) else {
            throw EngineError.invalidInput(.invalidNumericParameter)
        }
    }
}

public enum MarkSize: String, Codable, CaseIterable, Sendable {
    case extraSmall, small, medium, large, extraLarge

    public var strokeFraction: Double {
        switch self {
        case .extraSmall: 0.0025
        case .small: 0.004
        case .medium: 0.0075
        case .large: 0.012
        case .extraLarge: 0.018
        }
    }

    public var fontFraction: Double {
        switch self {
        case .extraSmall: 0.025
        case .small: 0.035
        case .medium: 0.055
        case .large: 0.08
        case .extraLarge: 0.11
        }
    }
}

public enum MarkShape: String, Codable, CaseIterable, Sendable {
    case rectangle, ellipse
}

public struct EditStroke: Codable, Hashable, Sendable {
    public enum Ink: String, Codable, CaseIterable, Sendable {
        case pen, marker, pencil

        var inkType: PKInk.InkType {
            switch self {
            case .pen: .pen
            case .marker: .marker
            case .pencil: .pencil
            }
        }

        /// Painted width; the live stroke matches it.
        public func width(_ size: MarkSize, shortSide: Double) -> Double {
            Double(EditOverlay.strokeWidth(for: size, shortSide: shortSide)) * (self == .marker ? 3 : 1)
        }

        /// Inverts PencilKit's measured width (docs/spikes.md).
        func pointSize(forWidth width: CGFloat) -> CGFloat {
            switch self {
            case .pen: (width + 4) / 2
            case .marker: width * 2
            case .pencil: width / 1.75
            }
        }
    }

    public static let maximumPoints = 4096
    public static let opacityRange = 0.1...1.0

    public var ink: Ink
    public var color: MarkColor
    public var size: MarkSize
    public var opacity: Double
    public var points: [EditPoint]

    public init(ink: Ink, color: MarkColor, size: MarkSize, opacity: Double, points: [EditPoint]) {
        self.ink = ink
        self.color = color
        self.size = size
        self.opacity = opacity
        self.points = points
    }

    func validate() throws {
        try color.validate()
        guard (1...Self.maximumPoints).contains(points.count), opacity.isFinite,
            Self.opacityRange.contains(opacity)
        else {
            throw EngineError.invalidInput(.invalidNumericParameter)
        }
        for point in points { try point.validate() }
    }
}

public enum EditMark: Codable, Hashable, Sendable {
    case redaction(rect: EditCrop, style: RedactionStyle)
    case shape(MarkShape, rect: EditCrop, color: MarkColor, size: MarkSize)
    case line(from: EditPoint, to: EditPoint, arrowhead: Bool, color: MarkColor, size: MarkSize)
    case text(String, at: EditPoint, color: MarkColor, size: MarkSize)
    case stroke(EditStroke)

    public var isAnnotation: Bool {
        switch self {
        case .redaction: false
        case .shape, .line, .text, .stroke: true
        }
    }

    public func validate() throws {
        switch self {
        case .redaction(let rect, _):
            try rect.validate()
        case .shape(_, let rect, let color, _):
            try rect.validate()
            try color.validate()
        case .line(let from, let to, _, let color, _):
            try color.validate()
            try from.validate()
            try to.validate()
            guard EditOverlay.isLongEnough(from: from, to: to) else {
                throw EngineError.invalidInput(.invalidNumericParameter)
            }
        case .text(let raw, let at, let color, _):
            try color.validate()
            try at.validate()
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= EditOverlay.maximumTextLength,
                !trimmed.contains(where: \.isNewline)
            else {
                throw EngineError.invalidInput(.invalidNumericParameter)
            }
        case .stroke(let stroke):
            try stroke.validate()
        }
    }
}

public struct EditOverlay: Codable, Hashable, Sendable, Identifiable {
    public static let maximumCount = 500
    public static let maximumTotalStrokePoints = 100_000
    public static let maximumTextLength = 200
    public static let minimumArrowLength = 0.01

    static let mosaicBlockFraction = 1.0 / 32.0
    static let arrowLengthTolerance = 1e-12

    public static func isLongEnough(from: EditPoint, to: EditPoint) -> Bool {
        hypot(to.x - from.x, to.y - from.y) > minimumArrowLength + arrowLengthTolerance
    }
    static let blurRadiusFraction = 0.035
    static let minimumBlurRadius = 12.0
    static let maximumBlurFraction = 0.05
    private static let minimumStrokeWidth = 1.0
    private static let minimumFontSize = 8.0
    private static let arrowHeadLengthScale = 3.8
    private static let arrowHeadMaxRatio = 0.45
    private static let arrowHeadWidthRatio = 0.48
    private static let arrowShaftInsetRatio = 0.75
    private static let heavyWeightTrait = 0.56
    private static let textStrokePercent = 12.0
    private static let inkSampleRate = 120.0
    private static let inkVirtualShortSide = 4000.0

    public var id: UUID
    public var mark: EditMark

    public init(id: UUID = UUID(), mark: EditMark) {
        self.id = id
        self.mark = mark
    }

    var isAnnotation: Bool { mark.isAnnotation }

    func validate() throws {
        try mark.validate()
    }

    static func strokeWidth(for size: MarkSize, shortSide: Double) -> CGFloat {
        CGFloat(max(minimumStrokeWidth, shortSide * size.strokeFraction))
    }

    /// Pixels; the app hit-tests text with it.
    public static func fontSize(for size: MarkSize, shortSide: Double) -> CGFloat {
        CGFloat(max(minimumFontSize, shortSide * size.fontFraction))
    }

    fileprivate static func heavyFont(size: CGFloat) -> CTFont {
        let base =
            CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
            ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
        let traits: [CFString: Any] = [kCTFontWeightTrait: heavyWeightTrait]
        let descriptor = CTFontDescriptorCreateCopyWithAttributes(
            CTFontCopyFontDescriptor(base), [kCTFontTraitsAttribute: traits] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    fileprivate static func drawShape(
        _ shape: MarkShape, _ rect: EditCrop, color: MarkColor, size: MarkSize, in context: CGContext,
        geometry: EditGeometry, canvas: CGSize, outputSize: CGSize, includingCrop: Bool
    ) {
        let corners = [
            EditPoint(x: rect.x, y: rect.y),
            EditPoint(x: rect.x + rect.width, y: rect.y),
            EditPoint(x: rect.x + rect.width, y: rect.y + rect.height),
            EditPoint(x: rect.x, y: rect.y + rect.height),
        ].map {
            pixelPoint($0, geometry: geometry, canvas: canvas, outputSize: outputSize, includingCrop: includingCrop)
        }
        guard let first = corners.first else { return }
        var minX = first.x
        var maxX = first.x
        var minY = first.y
        var maxY = first.y
        for corner in corners.dropFirst() {
            minX = min(minX, corner.x)
            maxX = max(maxX, corner.x)
            minY = min(minY, corner.y)
            maxY = max(maxY, corner.y)
        }
        let shortSide = Double(min(outputSize.width, outputSize.height))
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(strokeWidth(for: size, shortSide: shortSide))
        context.setLineJoin(.round)
        let bounds = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        switch shape {
        case .rectangle: context.stroke(bounds)
        case .ellipse: context.strokeEllipse(in: bounds)
        }
        context.restoreGState()
    }

    fileprivate static func drawLine(
        from: EditPoint, to: EditPoint, arrowhead: Bool, color: MarkColor, size: MarkSize, in context: CGContext,
        geometry: EditGeometry, canvas: CGSize, outputSize: CGSize, includingCrop: Bool
    ) {
        let start = pixelPoint(
            from, geometry: geometry, canvas: canvas, outputSize: outputSize, includingCrop: includingCrop)
        let end = pixelPoint(
            to, geometry: geometry, canvas: canvas, outputSize: outputSize, includingCrop: includingCrop)
        let dx = Double(end.x - start.x)
        let dy = Double(end.y - start.y)
        let length = hypot(dx, dy)
        guard length > 0.5 else { return }
        let shortSide = Double(min(outputSize.width, outputSize.height))
        let width = strokeWidth(for: size, shortSide: shortSide)
        guard arrowhead else {
            context.saveGState()
            context.setStrokeColor(color.cgColor)
            context.setLineWidth(width)
            context.setLineCap(.round)
            context.strokeLineSegments(between: [start, end])
            context.restoreGState()
            return
        }
        let headLength = min(length * arrowHeadMaxRatio, Double(width) * arrowHeadLengthScale)
        let headHalfWidth = headLength * arrowHeadWidthRatio
        let ux = dx / length
        let uy = dy / length
        let px = -uy
        let py = ux
        let shaftEnd = CGPoint(
            x: Double(end.x) - ux * headLength * arrowShaftInsetRatio,
            y: Double(end.y) - uy * headLength * arrowShaftInsetRatio)
        let leftWing = CGPoint(
            x: Double(end.x) - ux * headLength + px * headHalfWidth,
            y: Double(end.y) - uy * headLength + py * headHalfWidth)
        let rightWing = CGPoint(
            x: Double(end.x) - ux * headLength - px * headHalfWidth,
            y: Double(end.y) - uy * headLength - py * headHalfWidth)
        context.saveGState()
        context.setStrokeColor(color.cgColor)
        context.setLineWidth(width)
        context.setLineCap(.round)
        context.move(to: start)
        context.addLine(to: shaftEnd)
        context.strokePath()
        context.setFillColor(color.cgColor)
        context.move(to: end)
        context.addLine(to: leftWing)
        context.addLine(to: rightWing)
        context.closePath()
        context.fillPath()
        context.restoreGState()
    }

    fileprivate static func drawText(
        _ raw: String, at point: EditPoint, color: MarkColor, size: MarkSize, in context: CGContext,
        geometry: EditGeometry, canvas: CGSize, outputSize: CGSize, includingCrop: Bool
    ) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let center = pixelPoint(
            point, geometry: geometry, canvas: canvas, outputSize: outputSize, includingCrop: includingCrop)
        let shortSide = Double(min(outputSize.width, outputSize.height))
        let font = heavyFont(size: fontSize(for: size, shortSide: shortSide))
        let strokeAttributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color.cgColor,
            kCTStrokeColorAttributeName: color.outlineColor,
            kCTStrokeWidthAttributeName: textStrokePercent,
        ]
        let fillAttributes: [CFString: Any] = [
            kCTFontAttributeName: font,
            kCTForegroundColorAttributeName: color.cgColor,
        ]
        let strokeLine = CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, text as CFString, strokeAttributes as CFDictionary))
        let fillLine = CTLineCreateWithAttributedString(
            CFAttributedStringCreate(nil, text as CFString, fillAttributes as CFDictionary))
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        var leading: CGFloat = 0
        let lineWidth = CTLineGetTypographicBounds(fillLine, &ascent, &descent, &leading)
        let origin = CGPoint(x: center.x - lineWidth / 2, y: center.y - (ascent - descent) / 2)
        context.saveGState()
        context.textMatrix = .identity
        context.setLineJoin(.round)
        // Stroke first to preserve glyph stems.
        context.textPosition = origin
        CTLineDraw(strokeLine, context)
        context.textPosition = origin
        CTLineDraw(fillLine, context)
        context.restoreGState()
    }

    /// Batched: one PencilKit drawing per run.
    fileprivate static func drawStrokes(
        _ strokes: [EditOverlay], opacity: Double, in context: CGContext, pixelScale: CGFloat,
        geometry: EditGeometry, canvas: CGSize, outputSize: CGSize, includingCrop: Bool
    ) throws {
        let shortSide = Double(min(outputSize.width, outputSize.height))
        // PencilKit thins small widths; scale up.
        let virtualScale = CGFloat(inkVirtualShortSide / shortSide)
        let drawing = PKDrawing(
            strokes: strokes.compactMap { overlay -> PKStroke? in
                guard case .stroke(let stroke) = overlay.mark else { return nil }
                let width = CGFloat(stroke.ink.width(stroke.size, shortSide: shortSide))
                let pointSize = stroke.ink.pointSize(forWidth: width * virtualScale)
                let points = stroke.points.enumerated().map { index, point in
                    let mapped = geometry.outputPoint(point, canvas: canvas, includingCrop: includingCrop)
                    return PKStrokePoint(
                        location: CGPoint(
                            x: mapped.x * outputSize.width * virtualScale,
                            y: mapped.y * outputSize.height * virtualScale),
                        timeOffset: Double(index) / inkSampleRate, size: CGSize(width: pointSize, height: pointSize),
                        opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
                }
                let color = NSColor(
                    srgbRed: stroke.color.red, green: stroke.color.green, blue: stroke.color.blue, alpha: 1)
                return PKStroke(
                    ink: PKInk(stroke.ink.inkType, color: color),
                    path: PKStrokePath(controlPoints: points, creationDate: .distantPast), transform: .identity,
                    mask: nil, randomSeed: randomSeed(overlay.id))
            })
        let virtualOutput = CGRect(
            x: 0, y: 0, width: outputSize.width * virtualScale, height: outputSize.height * virtualScale)
        let virtualBounds = drawing.bounds.intersection(virtualOutput)
        guard !virtualBounds.isEmpty else { return }
        let bounds = CGRect(
            x: virtualBounds.minX / virtualScale, y: virtualBounds.minY / virtualScale,
            width: virtualBounds.width / virtualScale, height: virtualBounds.height / virtualScale)
        // PencilKit inverts ink colours in dark appearances.
        guard let appearance = NSAppearance(named: .aqua) else {
            throw EngineError.encodeFailed("ink appearance unavailable")
        }
        var image: CGImage?
        appearance.performAsCurrentDrawingAppearance {
            var rect = CGRect(origin: .zero, size: virtualBounds.size)
            image = drawing.image(from: virtualBounds, scale: pixelScale / virtualScale).cgImage(
                forProposedRect: &rect, context: nil, hints: nil)
        }
        guard let image else { throw EngineError.encodeFailed("ink rasterization failed") }
        context.saveGState()
        context.setAlpha(opacity)
        context.draw(
            image,
            in: CGRect(x: bounds.minX, y: outputSize.height - bounds.maxY, width: bounds.width, height: bounds.height))
        context.restoreGState()
    }

    /// Pencil grain stays put across redraws.
    private static func randomSeed(_ id: UUID) -> UInt32 {
        withUnsafeBytes(of: id.uuid) { bytes in
            bytes.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 }
        }
    }

    private static func pixelPoint(
        _ point: EditPoint, geometry: EditGeometry, canvas: CGSize, outputSize: CGSize, includingCrop: Bool
    ) -> CGPoint {
        let normalized = geometry.outputPoint(point, canvas: canvas, includingCrop: includingCrop)
        return CGPoint(x: normalized.x * outputSize.width, y: (1 - normalized.y) * outputSize.height)
    }
}

public struct TimedOverlay: Codable, Hashable, Sendable, Identifiable {
    public var overlay: EditOverlay
    public var sourceIndex: Int
    public var start: Double
    public var end: Double
    public var id: UUID { overlay.id }

    public init(overlay: EditOverlay, sourceIndex: Int = 0, start: Double, end: Double) {
        self.overlay = overlay
        self.sourceIndex = sourceIndex
        self.start = start
        self.end = end
    }
}

extension [EditOverlay] {
    /// Counted against `maximumTotalStrokePoints`.
    public var strokePointCount: Int {
        reduce(0) { total, overlay in
            if case .stroke(let stroke) = overlay.mark { return total + stroke.points.count }
            return total
        }
    }

    func validate() throws {
        guard count <= EditOverlay.maximumCount, strokePointCount <= EditOverlay.maximumTotalStrokePoints else {
            throw EngineError.invalidInput(.invalidNumericParameter)
        }
        var identifiers = Set<UUID>()
        for overlay in self {
            guard identifiers.insert(overlay.id).inserted else {
                throw EngineError.invalidInput(.invalidNumericParameter)
            }
            try overlay.validate()
        }
    }

    /// Canvas masks applied in source pixels.
    func redacting(
        _ source: CIImage, fullCanvasSize: CGSize? = nil, canvas: CGRect? = nil,
        canvasFromSource: CGAffineTransform = .identity
    ) throws -> CIImage {
        let regions = try maskRegions(
            in: source.extent, canvas: canvas ?? source.extent, fullCanvasSize: fullCanvasSize,
            canvasFromSource: canvasFromSource)
        guard !regions.isEmpty else { return source }
        let clear = CIImage(color: .clear).cropped(to: source.extent)
        func replacing(_ image: CIImage, in region: CGRect, with replacement: CIImage) -> CIImage {
            // Alpha mask replaces semi-transparent pixels cleanly.
            let mask = CIImage(color: .white).cropped(to: region).composited(over: clear)
            return replacement.applyingFilter(
                "CIBlendWithAlphaMask",
                parameters: [kCIInputBackgroundImageKey: image, kCIInputMaskImageKey: mask]
            ).cropped(to: source.extent)
        }
        // Mosaic and blur never read solid pixels.
        var solid = source
        for region in regions where region.style == .solid {
            solid = replacing(solid, in: region.pixels, with: CIImage(color: .black).cropped(to: region.pixels))
        }
        // Blur resamples; keep it off covered pixels.
        if solid !== source { solid = solid.insertingIntermediate(cache: false) }
        var current = solid
        for region in regions where region.style != .solid {
            let replacement =
                region.style == .mosaic
                ? try MosaicBlocks.apply(to: solid, region: region.pixels, origin: region.origin, block: region.block)
                : solid.cropped(to: region.pixels).clampedToExtent()
                    .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: region.blurRadius])
                    .cropped(to: region.pixels)
            current = replacing(current, in: region.pixels, with: replacement)
        }
        // Later resampling must not reach hidden pixels.
        return current.insertingIntermediate(cache: false)
    }

    /// Canvas regions in source pixels, rounded outward.
    func maskRegions(
        in source: CGRect, canvas: CGRect, fullCanvasSize: CGSize? = nil,
        canvasFromSource: CGAffineTransform = .identity
    ) throws -> [MaskRegion] {
        let shortSide = Swift.min(canvas.width, canvas.height)
        guard shortSide > 0 else { return [] }
        let reference = fullCanvasSize ?? canvas.size
        let referenceShortSide = Swift.min(reference.width, reference.height)
        let renderScale = shortSide / referenceShortSide
        let toSource = canvasFromSource.inverted()
        // Only right-angle maps keep regions rectangular.
        guard toSource.b == 0 && toSource.c == 0 || toSource.a == 0 && toSource.d == 0 else {
            throw EngineError.invalidInput(.invalidNumericParameter)
        }
        let block = Swift.max(1, referenceShortSide * EditOverlay.mosaicBlockFraction) * renderScale
        let blurRadius =
            Swift.min(
                referenceShortSide * EditOverlay.maximumBlurFraction,
                Swift.max(EditOverlay.minimumBlurRadius, referenceShortSide * EditOverlay.blurRadiusFraction))
            * renderScale * abs(toSource.a * toSource.d - toSource.b * toSource.c).squareRoot()
        // Float error must not grow exact edges.
        let tolerance = 1e-6
        return compactMap { overlay in
            guard case .redaction(let crop, let style) = overlay.mark else { return nil }
            let left = floor(canvas.minX + crop.x * canvas.width)
            let right = ceil(canvas.minX + (crop.x + crop.width) * canvas.width)
            let bottom = floor(canvas.minY + (1 - crop.y - crop.height) * canvas.height)
            let top = ceil(canvas.minY + (1 - crop.y) * canvas.height)
            let region = CGRect(x: left, y: bottom, width: right - left, height: top - bottom).intersection(canvas)
            guard !region.isEmpty else { return nil }
            let mapped = region.applying(toSource)
            let minX = floor(mapped.minX + tolerance)
            let minY = floor(mapped.minY + tolerance)
            let pixels = CGRect(
                x: minX, y: minY, width: ceil(mapped.maxX - tolerance) - minX,
                height: ceil(mapped.maxY - tolerance) - minY
            ).intersection(source)
            guard !pixels.isEmpty else { return nil }
            // Signed steps anchor blocks at canvas corners.
            let steps = CGVector(dx: (toSource.a + toSource.c) * block, dy: (toSource.b + toSource.d) * block)
            return MaskRegion(
                pixels: pixels, style: style, origin: CGPoint(x: region.minX, y: region.minY).applying(toSource),
                block: steps, blurRadius: blurRadius)
        }
    }

    func annotating(
        _ image: CIImage, geometry: EditGeometry, canvas: CGSize, includingCrop: Bool = true,
        fullOutputSize: CGSize? = nil, annotationCache: EditAnnotationCache? = nil
    ) throws -> CIImage {
        let extent = image.extent
        let layer: CIImage?
        if let annotationCache {
            let outputSize =
                fullOutputSize ?? (includingCrop ? geometry.outputSize(canvas) : geometry.canvasSize(canvas))
            layer = try annotationCache.layer(
                for: self, size: extent.size, geometry: geometry, canvas: canvas,
                includingCrop: includingCrop, fullOutputSize: outputSize)
        } else {
            layer = try annotationLayer(
                size: extent.size, geometry: geometry, canvas: canvas, includingCrop: includingCrop,
                fullOutputSize: fullOutputSize)
        }
        guard let layer else { return image }
        let positioned =
            extent.origin == .zero
            ? layer
            : layer.transformed(by: CGAffineTransform(translationX: extent.minX, y: extent.minY))
        return try image.overlaid(by: positioned).cropped(to: extent)
    }

    func annotationLayer(
        size: CGSize, geometry: EditGeometry, canvas: CGSize, includingCrop: Bool = true,
        fullOutputSize: CGSize? = nil
    ) throws -> CIImage? {
        try renderedAnnotationLayer(
            size: size, geometry: geometry, canvas: canvas, includingCrop: includingCrop,
            fullOutputSize: fullOutputSize)?.image
    }

    fileprivate func renderedAnnotationLayer(
        size: CGSize, geometry: EditGeometry, canvas: CGSize, includingCrop: Bool = true,
        fullOutputSize: CGSize? = nil
    ) throws -> (image: CIImage, bytes: Int64)? {
        let annotations = allSatisfy(\.isAnnotation) ? self : filter(\.isAnnotation)
        guard !annotations.isEmpty else { return nil }
        guard let width = Int(exactly: size.width.rounded()), let height = Int(exactly: size.height.rounded()),
            width > 0, height > 0, canvas.width > 0, canvas.height > 0
        else { return nil }
        let outputSize = fullOutputSize ?? (includingCrop ? geometry.outputSize(canvas) : geometry.canvasSize(canvas))
        guard outputSize.width > 0, outputSize.height > 0 else { return nil }
        guard
            let context = CGContext(
                data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                space: PixelBuffer.sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        context.setAllowsAntialiasing(true)
        context.setShouldAntialias(true)
        let pixelScale = CGFloat(width) / outputSize.width
        context.scaleBy(x: pixelScale, y: CGFloat(height) / outputSize.height)
        var strokes: [EditOverlay] = []
        func drawStrokes(_ run: [EditOverlay], opacity: Double = 1) throws {
            guard !run.isEmpty else { return }
            try EditOverlay.drawStrokes(
                run, opacity: opacity, in: context, pixelScale: pixelScale, geometry: geometry, canvas: canvas,
                outputSize: outputSize, includingCrop: includingCrop)
        }
        for overlay in annotations {
            // Pencil ignores ink alpha.
            if case .stroke(let stroke) = overlay.mark {
                if stroke.opacity >= 1 {
                    strokes.append(overlay)
                } else {
                    try drawStrokes(strokes)
                    strokes.removeAll()
                    try drawStrokes([overlay], opacity: stroke.opacity)
                }
                continue
            }
            try drawStrokes(strokes)
            strokes.removeAll()
            switch overlay.mark {
            case .redaction, .stroke:
                break
            case .shape(let shape, let rect, let color, let markSize):
                EditOverlay.drawShape(
                    shape, rect, color: color, size: markSize, in: context, geometry: geometry, canvas: canvas,
                    outputSize: outputSize, includingCrop: includingCrop)
            case .line(let from, let to, let arrowhead, let color, let markSize):
                EditOverlay.drawLine(
                    from: from, to: to, arrowhead: arrowhead, color: color, size: markSize, in: context,
                    geometry: geometry, canvas: canvas,
                    outputSize: outputSize, includingCrop: includingCrop)
            case .text(let raw, let at, let color, let markSize):
                EditOverlay.drawText(
                    raw, at: at, color: color, size: markSize, in: context, geometry: geometry, canvas: canvas,
                    outputSize: outputSize, includingCrop: includingCrop)
            }
        }
        try drawStrokes(strokes)
        guard let rendered = context.makeImage() else { return nil }
        return (CIImage(cgImage: rendered), Int64(rendered.bytesPerRow) * Int64(rendered.height))
    }
}

extension CIImage {
    /// Blends like the live stroke: encoded sRGB.
    func overlaid(by annotations: CIImage) throws -> CIImage {
        guard let space = CGColorSpace(name: CGColorSpace.extendedSRGB),
            let base = matchedFromWorkingSpace(to: space),
            let layer = annotations.matchedFromWorkingSpace(to: space),
            let blended = layer.composited(over: base).matchedToWorkingSpace(from: space)
        else { throw EngineError.encodeFailed("annotation blending unavailable") }
        return blended
    }
}

// Filter requests may render concurrently.
final class EditAnnotationCache: @unchecked Sendable {
    private struct ContentKey: Equatable {
        let overlays: [EditOverlay]
        let geometry: EditGeometry
    }

    private struct RenderKey: Equatable {
        let width: Int
        let height: Int
        let canvas: CGSize
        let includingCrop: Bool
        let fullOutputSize: CGSize
    }

    private struct Entry {
        let key: RenderKey
        let layer: CIImage
        let bytes: Int64
    }

    private let lock = NSLock()
    private let maximumBytes: Int64
    private let maximumEntries: Int
    private var contentKey: ContentKey?
    private var entries: [Entry] = []
    private var cachedBytes: Int64 = 0
    private var buildTotal = 0

    // Video keeps one full-resolution layer.
    init(maximumBytes: Int64 = .max, maximumEntries: Int = 1) {
        self.maximumBytes = max(0, maximumBytes)
        self.maximumEntries = max(0, maximumEntries)
    }

    var buildCount: Int { lock.withLock { buildTotal } }
    var entryCount: Int { lock.withLock { entries.count } }
    var retainedBytes: Int64 { lock.withLock { cachedBytes } }

    func layer(
        for overlays: [EditOverlay], size: CGSize, geometry: EditGeometry, canvas: CGSize,
        includingCrop: Bool = true, fullOutputSize: CGSize
    ) throws -> CIImage? {
        let annotations = overlays.allSatisfy(\.isAnnotation) ? overlays : overlays.filter(\.isAnnotation)
        guard !annotations.isEmpty else {
            lock.withLock { clearLocked() }
            return nil
        }
        guard let width = Int(exactly: size.width.rounded()), let height = Int(exactly: size.height.rounded()),
            width > 0, height > 0, canvas.width > 0, canvas.height > 0,
            fullOutputSize.width > 0, fullOutputSize.height > 0
        else { return nil }
        let content = ContentKey(overlays: annotations, geometry: geometry)
        let render = RenderKey(
            width: width, height: height, canvas: canvas, includingCrop: includingCrop, fullOutputSize: fullOutputSize)
        if let hit = lock.withLock({ lookupLocked(content: content, render: render) }) {
            return hit
        }
        guard
            let rendered = try annotations.renderedAnnotationLayer(
                size: size, geometry: geometry, canvas: canvas, includingCrop: includingCrop,
                fullOutputSize: fullOutputSize)
        else { return nil }
        lock.withLock {
            buildTotal += 1
            storeLocked(content: content, render: render, layer: rendered.image, bytes: rendered.bytes)
        }
        return rendered.image
    }

    private func lookupLocked(content: ContentKey, render: RenderKey) -> CIImage? {
        guard contentKey == content else {
            clearLocked()
            return nil
        }
        guard let index = entries.firstIndex(where: { $0.key == render }) else { return nil }
        if index != entries.count - 1 {
            let entry = entries.remove(at: index)
            entries.append(entry)
        }
        return entries.last?.layer
    }

    private func storeLocked(content: ContentKey, render: RenderKey, layer: CIImage, bytes: Int64) {
        if contentKey != content {
            clearLocked()
        }
        guard maximumEntries > 0, bytes <= maximumBytes else { return }
        contentKey = content
        if let existing = entries.firstIndex(where: { $0.key == render }) {
            cachedBytes -= entries.remove(at: existing).bytes
        }
        while !entries.isEmpty && (entries.count >= maximumEntries || cachedBytes + bytes > maximumBytes) {
            cachedBytes -= entries.removeFirst().bytes
        }
        entries.append(Entry(key: render, layer: layer, bytes: bytes))
        cachedBytes += bytes
    }

    private func clearLocked() {
        contentKey = nil
        entries.removeAll()
        cachedBytes = 0
    }
}
