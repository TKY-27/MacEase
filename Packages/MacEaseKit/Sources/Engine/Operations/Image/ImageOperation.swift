import Foundation
import ImageIO
import UniformTypeIdentifiers

extension UTType {
    init(imageIOIdentifier identifier: String) {
        // Reimporting registered types can alias RAW formats.
        self = UTType(identifier) ?? UTType(importedAs: identifier, conformingTo: .image)
    }
}

public enum ImageFormat: String, Codable, CaseIterable, Sendable {
    case png
    case jpeg
    case heic
    case webp
    case avif
    case jxl
    case gif
    case tiff
    case bmp
    case tga
    case ico
    case icns
    case svg
    case pdf

    public var fileExtension: String {
        switch self {
        case .jpeg: "jpg"
        default: rawValue
        }
    }

    var holdsAnimation: Bool { [.gif, .png, .webp].contains(self) }

    var holdsAlpha: Bool { ![.jpeg, .bmp].contains(self) }

    var usesQuality: Bool { [.jpeg, .heic, .webp, .avif, .jxl].contains(self) }

    var holdsMetadata: Bool { [.jpeg, .png, .heic, .webp, .avif, .jxl, .tiff].contains(self) }

    var contentType: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .heic: .heic
        case .webp: .webP
        case .avif: UTType("public.avif") ?? .image
        case .jxl: UTType("public.jpeg-xl") ?? .image
        case .gif: .gif
        case .tiff: .tiff
        case .bmp: .bmp
        case .tga: UTType(imageIOIdentifier: "com.truevision.tga-image")
        case .ico: .ico
        case .icns: .icns
        case .svg: .svg
        case .pdf: .pdf
        }
    }

    public static var supportsTGA: Bool {
        let identifier = ImageFormat.tga.contentType.identifier
        return (CGImageSourceCopyTypeIdentifiers() as? [String])?.contains(identifier) == true
            && (CGImageDestinationCopyTypeIdentifiers() as? [String])?.contains(identifier) == true
    }

    /// `nil` for unwritable formats such as RAW.
    init?(contentType: UTType) {
        if contentType.conforms(to: .rawImage) { return nil }
        if contentType.conforms(to: .heics) {
            self = .heic
            return
        }
        guard let format = Self.allCases.first(where: { contentType.conforms(to: $0.contentType) }) else {
            return nil
        }
        self = format
    }
}

public enum ImageSize: Codable, Hashable, Sendable {
    case percent(Double)
    case width(Int)
    case height(Int)
    case fit(width: Int, height: Int)
    /// Aspect lock off.
    case exact(width: Int, height: Int)
    case longEdge(Int)
}

public struct ImageResize: Codable, Hashable, Sendable {
    public var size: ImageSize
    public var allowsUpscale: Bool

    public init(size: ImageSize, allowsUpscale: Bool = false) {
        self.size = size
        self.allowsUpscale = allowsUpscale
    }
}

public enum QualityLevel: String, Codable, CaseIterable, Sendable {
    case high
    case medium
    case low
}

public enum CompressionGoal: Codable, Hashable, Sendable {
    case level(QualityLevel)
    case quality(Int)
    /// The final target, without headroom.
    case bytes(Int64)
    case platform(PlatformPreset)
    case export(MediaLimits)
}

public struct ImageCompression: Codable, Hashable, Sendable {
    public var goal: CompressionGoal
    public var allowsDownscale: Bool
    public var allowsFrameRateReduction: Bool
    /// Strip metadata even without recompression.
    public var stripsGPS: Bool

    public init(goal: CompressionGoal, allowsDownscale: Bool, allowsFrameRateReduction: Bool, stripsGPS: Bool) {
        self.goal = goal
        self.allowsDownscale = allowsDownscale
        self.allowsFrameRateReduction = allowsFrameRateReduction
        self.stripsGPS = stripsGPS
    }
}

public struct ImageConversion: Codable, Hashable, Sendable {
    public var format: ImageFormat
    /// `nil` uses the settings default.
    public var quality: Int?
    public var svgColors: Int

    public init(format: ImageFormat, quality: Int? = nil, svgColors: Int = SVGColors.default) {
        self.format = format
        self.quality = quality
        self.svgColors = svgColors
    }
}

public enum SVGColors {
    public static let `default` = 8
}

public enum FlipAxis: String, Codable, CaseIterable, Sendable {
    case horizontal
    case vertical
}

public enum MaskSource: Codable, Hashable, Sendable {
    case subject
    case person
    /// Tolerance is a fraction of RGB range.
    case colorKey(RGBColor, tolerance: Double)
}

public enum BackgroundFill: Codable, Hashable, Sendable {
    case transparent
    case color(RGBColor)
    /// Radius in pixels.
    case blur(radius: Double)
}

public struct BackgroundOptions: Codable, Hashable, Sendable {
    public static let defaultBlurRadius = 24.0

    public var mask: MaskSource
    public var fill: BackgroundFill

    public init(mask: MaskSource, fill: BackgroundFill) {
        self.mask = mask
        self.fill = fill
    }
}

public enum BackdropStyle: String, Codable, CaseIterable, Sendable {
    case light
    case dark
    case blue
    case sand
}

public enum ImageJoinLayout: String, Codable, Sendable {
    case vertical, horizontal, grid
}

public enum ImageOperation: Codable, Hashable, Sendable {
    case edit(ImageEdit)
    case resize(ImageResize)
    case compress(ImageCompression)
    case convert(ImageConversion)
    case hdrToSDR
    /// Clockwise; `nil` fill means transparent corners.
    case rotate(degrees: Double, fill: RGBColor?)
    case flip(FlipAxis)
    case trimBorders
    case background(BackgroundOptions)
    case backdrop(BackdropStyle)
    case stripMetadata(Set<MetadataField>)
    case ocr(TextOutput)
    case toPDF
    case join(ImageJoinLayout)
    case toGIF(framesPerSecond: Int)
    case frames
}
