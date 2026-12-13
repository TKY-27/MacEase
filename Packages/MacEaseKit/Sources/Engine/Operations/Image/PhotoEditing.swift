import CoreGraphics
import CoreImage
import Formats
import Foundation

public struct PhotoEditorDetails: Sendable {
    public let size: CGSize
    public let containsHDR: Bool
    public let requiresNewFile: Bool
    public let requiresSDRForGeometry: Bool
    public let fileExtension: String
    public let stamp: MediaSourceStamp
}

public actor PhotoEditorSource {
    public let details: PhotoEditorDetails
    private let document: ImageDocument
    private var sdr: ImageDocument?
    private let context = ImagePixels.sharedContext
    let annotationCache = EditAnnotationCache(maximumBytes: 64 * 1024 * 1024, maximumEntries: 2)
    private var maskedSource: (sdr: Bool, redactions: [EditOverlay], image: CGImage)?
    private var automaticFilters: (sdr: Bool, redactions: [EditOverlay], filters: [CIFilter])?
    private var previewSource: (dimension: Int, sdr: Bool, redactions: [EditOverlay], image: CGImage)?
    private var interactiveSource: (dimension: Int, sdr: Bool, redactions: [EditOverlay], image: CGImage)?
    private var renderedPreview: (edit: ImageEdit, dimension: Int, crop: Bool, allowsSDR: Bool, image: CGImage)?
    private var thumbnailSource: (dimension: Int, redactions: [EditOverlay], image: CGImage)?

    public static func open(_ url: URL) async throws -> PhotoEditorSource {
        let stamp = try MediaSourceStamp(url: url)
        let document = try await ImageDocument.load(url)
        try PhotoEditing.requireStill(document)
        try stamp.validate(url)
        return PhotoEditorSource(document: document, stamp: stamp)
    }

    private init(document: ImageDocument, stamp: MediaSourceStamp) {
        self.document = document
        details = PhotoEditorDetails(
            size: CGSize(width: document.first.width, height: document.first.height),
            containsHDR: document.containsHDR, requiresNewFile: document.format == nil,
            requiresSDRForGeometry: document.containsHDRPixels, fileExtension: document.writableFormat.fileExtension,
            stamp: stamp)
    }

    public func render(
        _ edit: ImageEdit, maximumDimension: Int = 1600, cropPreview: Bool = false, allowsSDR: Bool = true
    ) throws -> CGImage {
        try Task.checkCancellation()
        try edit.validate()
        guard maximumDimension > 0, maximumDimension <= 8192 else {
            throw EngineError.invalidInput(.invalidNumericParameter)
        }
        if let renderedPreview, renderedPreview.edit == edit, renderedPreview.dimension == maximumDimension,
            renderedPreview.crop == cropPreview, renderedPreview.allowsSDR == allowsSDR
        {
            return renderedPreview.image
        }
        let reference: ImageDocument
        let usesSDR =
            document.containsHDR && (edit.changesColor || document.containsHDRPixels || edit.geometry.straighten != 0)
        if usesSDR {
            guard edit.changesColor || allowsSDR else { throw EngineError.imageHDRUnsupported }
            if sdr == nil { sdr = try document.toneMappedToSDR() }
            guard let sdr else { throw EngineError.hdrConversionUnsupported }
            reference = sdr
        } else {
            reference = document
        }
        let redactions = edit.overlays.filter { !$0.isAnnotation }
        let filters = try automaticFilters(edit, reference: reference, isSDR: usesSDR, redactions: redactions)
        let dimensions = CGSize(width: reference.first.width, height: reference.first.height)
        let output = cropPreview ? edit.geometry.canvasSize(dimensions) : edit.geometry.outputSize(dimensions)
        let sourceScale = min(1, Double(maximumDimension) / max(output.width, output.height))
        let sourceDimension = min(8192, max(1, Int(ceil(max(dimensions.width, dimensions.height) * sourceScale))))
        let source = try previewImage(
            reference.first, maximumDimension: sourceDimension, isSDR: usesSDR,
            interactive: maximumDimension <= 960, redactions: redactions)
        var prepared = edit
        if prepared.overlays.contains(where: { !$0.isAnnotation }) {
            prepared.overlays.removeAll { !$0.isAnnotation }
        }
        let image = try PhotoEditing.image(
            source, edit: prepared,
            automaticFilters: filters, includingCrop: !cropPreview,
            maximumDimension: maximumDimension, annotationSize: output,
            annotationCache: annotationCache)
        guard
            let rendered = context.createCGImage(
                image, from: image.extent.integral,
                format: .RGBA8, colorSpace: ImagePixels.workingSpace(of: reference.first))
        else {
            throw EngineError.encodeFailed("editor preview")
        }
        try Task.checkCancellation()
        renderedPreview = (edit, maximumDimension, cropPreview, allowsSDR, rendered)
        return rendered
    }

    /// SDR, cropped, before adjustments; previews stay cached.
    public func thumbnail(_ edit: ImageEdit, maximumDimension: Int) throws -> CGImage {
        try Task.checkCancellation()
        try edit.validate()
        guard maximumDimension > 0, maximumDimension <= 1024 else {
            throw EngineError.invalidInput(.invalidNumericParameter)
        }
        if document.containsHDR, sdr == nil { sdr = try document.toneMappedToSDR() }
        let reference = document.containsHDR ? sdr : document
        guard let reference else { throw EngineError.hdrConversionUnsupported }
        let redactions = edit.overlays.filter { !$0.isAnnotation }
        let filters = try automaticFilters(
            edit, reference: reference, isSDR: document.containsHDR, redactions: redactions)
        let dimensions = CGSize(width: reference.first.width, height: reference.first.height)
        let output = edit.geometry.outputSize(dimensions)
        let scale = min(1, Double(maximumDimension) / max(output.width, output.height))
        let sourceDimension = max(1, Int(ceil(max(dimensions.width, dimensions.height) * scale)))
        let source: CGImage
        if let thumbnailSource, thumbnailSource.dimension == sourceDimension,
            thumbnailSource.redactions == redactions
        {
            source = thumbnailSource.image
        } else {
            // The preview's smaller source shrinks faster.
            let cached = previewSource.flatMap { cached in
                cached.sdr == document.containsHDR && cached.redactions == redactions
                    && cached.dimension >= sourceDimension ? cached.image : nil
            }
            let larger = try cached ?? masked(reference.first, isSDR: document.containsHDR, redactions: redactions)
            let shrink = min(1, Double(sourceDimension) / Double(max(larger.width, larger.height)))
            source =
                shrink == 1
                ? larger
                : try ImagePixels.scaled(
                    larger, width: max(1, Int(Double(larger.width) * shrink)),
                    height: max(1, Int(Double(larger.height) * shrink)))
            thumbnailSource = (sourceDimension, redactions, source)
        }
        var plain = edit
        plain.adjustments = MediaAdjustments()
        plain.overlays = []
        let image = try PhotoEditing.image(
            source, edit: plain, automaticFilters: filters, maximumDimension: maximumDimension)
        guard
            let rendered = context.createCGImage(
                image, from: image.extent.integral, format: .RGBA8,
                colorSpace: ImagePixels.workingSpace(of: reference.first))
        else { throw EngineError.encodeFailed("editor thumbnail") }
        return rendered
    }

    private func automaticFilters(
        _ edit: ImageEdit, reference: ImageDocument, isSDR: Bool, redactions: [EditOverlay]
    ) throws -> [CIFilter] {
        guard edit.autoEnhance else { return [] }
        if let automaticFilters, automaticFilters.sdr == isSDR, automaticFilters.redactions == redactions {
            return automaticFilters.filters
        }
        let filters = try PhotoEditing.automaticFilters(
            for: masked(reference.first, isSDR: isSDR, redactions: redactions))
        automaticFilters = (isSDR, redactions, filters)
        return filters
    }

    private func previewImage(
        _ source: CGImage, maximumDimension: Int, isSDR: Bool, interactive: Bool, redactions: [EditOverlay]
    ) throws
        -> CGImage
    {
        if interactive, let interactiveSource, interactiveSource.dimension == maximumDimension,
            interactiveSource.sdr == isSDR, interactiveSource.redactions == redactions
        {
            return interactiveSource.image
        }
        if let previewSource, previewSource.dimension == maximumDimension, previewSource.sdr == isSDR,
            previewSource.redactions == redactions
        {
            return previewSource.image
        }
        let scale = min(1, Double(maximumDimension) / Double(max(source.width, source.height)))
        let width = max(1, Int(Double(source.width) * scale))
        let height = max(1, Int(Double(source.height) * scale))
        let preview: CGImage
        if interactive, !redactions.isEmpty {
            // Same stage; dragging skips the copy.
            let image = try redactions.redacting(CIImage(cgImage: source))
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            guard
                let rendered = context.createCGImage(
                    image, from: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8,
                    colorSpace: ImagePixels.workingSpace(of: source))
            else { throw EngineError.encodeFailed("masked editor preview") }
            preview = rendered
        } else {
            let full = try masked(source, isSDR: isSDR, redactions: redactions)
            preview = scale == 1 ? full : try ImagePixels.scaled(full, width: width, height: height)
        }
        if interactive {
            interactiveSource = (maximumDimension, isSDR, redactions, preview)
        } else {
            previewSource = (maximumDimension, isSDR, redactions, preview)
        }
        return preview
    }

    private func masked(_ source: CGImage, isSDR: Bool, redactions: [EditOverlay]) throws -> CGImage {
        if let maskedSource, maskedSource.sdr == isSDR, maskedSource.redactions == redactions {
            return maskedSource.image
        }
        let image = try ImagePixels.masked(source, by: redactions)
        maskedSource = (isSDR, redactions, image)
        return image
    }
}

enum PhotoEditing {
    static func requireStill(_ document: ImageDocument) throws {
        guard !document.isAnimated, !document.isMultiPage, document.frameCount == 1 else {
            throw EngineError.invalidInput(
                .malformed(
                    String(
                        localized:
                            "Edit Photo supports a single still image. Animated and multipage images are not supported."
                    )))
        }
    }

    static func automaticFilters(for image: CGImage) -> [CIFilter] {
        CIImage(cgImage: image).autoAdjustmentFilters(options: [
            .enhance: true, .redEye: false, .crop: false, .level: false,
        ])
    }

    /// `nil` filters analyse the masked source.
    static func image(
        _ source: CGImage, edit: ImageEdit, automaticFilters: [CIFilter]? = nil, includingCrop: Bool = true,
        maximumDimension: Int? = nil, annotationSize: CGSize? = nil, annotationCache: EditAnnotationCache? = nil
    ) throws -> CIImage {
        // Everything below reads only the masked source.
        let masked = try ImagePixels.masked(source, by: edit.overlays)
        let filters = edit.autoEnhance ? automaticFilters ?? Self.automaticFilters(for: masked) : []
        let sourceImage = CIImage(cgImage: masked)
        let canvasSize = sourceImage.extent.size
        var image = edit.geometry.applying(to: sourceImage, includingCrop: includingCrop)
        for filter in filters {
            filter.setValue(image, forKey: kCIInputImageKey)
            guard let output = filter.outputImage else { throw EngineError.encodeFailed("automatic correction") }
            image = output
        }
        image = edit.adjustments.applying(to: image)
        let fullOutputSize = annotationSize ?? image.extent.size
        if let maximumDimension {
            let scale = min(1, Double(maximumDimension) / max(image.extent.width, image.extent.height))
            if scale < 1 {
                image = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            }
        }
        return try edit.overlays.annotating(
            image, geometry: edit.geometry, canvas: canvasSize, includingCrop: includingCrop,
            fullOutputSize: fullOutputSize, annotationCache: annotationCache)
    }

    static func run(_ edit: ImageEdit, url: URL, context: ItemContext) async throws -> ItemResult {
        try edit.validate()
        try edit.sourceStamp?.validate(url)
        guard !edit.isIdentity else { return .skipped(.alreadyDone) }
        if edit.masksContent { context.requirePrivateStaging() }
        let opened = try await ImageDocument.load(url)
        try requireStill(opened)
        // Tone mapping and analysis skip covered pixels.
        let loaded = edit.masksContent ? try opened.masked(by: edit.overlays) : opened
        if edit.masksContent, MaskedOutput.withholds(opened.metadata) || !opened.gainMaps.isEmpty {
            context.warn(.maskedContentDropped)
        }
        var drawn = edit
        drawn.overlays.removeAll { !$0.isAnnotation }
        let forceNew = loaded.containsHDR && edit.changesColor
        let prepared = try ImageOutput.prepared(
            loaded, as: loaded.writableFormat, context: context,
            derived: forceNew, preservesGainMaps: !edit.changesColor && edit.geometry.straighten == 0)
        let result = try await ImageOutput.transformed(
            prepared, as: prepared.writableFormat, context: context,
            geometry: { source, output in
                let size = CGSize(width: source.width, height: source.height)
                let bounds = edit.geometry.crop.rect(in: edit.geometry.canvasSize(size))
                // Gain maps use top-left coordinates.
                let flipSource = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: size.height)
                let flipOutput = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: Double(output.height))
                let transform = flipSource.concatenating(edit.geometry.transform(size))
                    .concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY))
                    .concatenating(flipOutput)
                return GainMapGeometry(
                    source: size, output: CGSize(width: output.width, height: output.height),
                    transform: transform, swapsAxes: !edit.geometry.quarterTurns.isMultiple(of: 2))
            }
        ) { source in
            try ImagePixels.render(image(source, edit: drawn), like: source)
        }
        try edit.sourceStamp?.validate(url)
        var saved = result
        if forceNew, case .replace(_, let staged) = result {
            let name =
                url.deletingPathExtension().lastPathComponent + "_edited." + prepared.writableFormat.fileExtension
            saved = .derived(nextTo: url, outputs: [StagedFile(url: staged.url, name: name, check: .sdrImage)])
        }
        return edit.masksContent ? saved.hidingSourceContent : saved
    }
}
