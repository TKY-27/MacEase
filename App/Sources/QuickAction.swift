import Engine
import Foundation
import MenuCatalog

extension MenuEntry {
    func matchingInputs(_ inputs: [URL]) -> [URL] {
        return inputs.filter {
            let inputKind = FileKind(fileURL: $0)
            return kind == .any ? inputKind != .folder : inputKind == kind
        }
    }

    func matchesRepeatSlot(_ other: MenuEntry) -> Bool {
        op == other.op && preset == other.preset && targetBytes == other.targetBytes
            && resizeValue == other.resizeValue && rotationDegrees == other.rotationDegrees
            && frameRate == other.frameRate && targetLoudness == other.targetLoudness
    }
}

// Defaults outside the saved operation options.
struct RepeatDefaults: Equatable {
    private var outputMode: Settings.OutputMode?
    private var permanentDelete: Bool?
    private var unpreservedStreams: Settings.UnpreservedStreamsChoice?
    private var allowDownscale: Bool?
    private var allowFrameRateReduction: Bool?
    private var image: ImageSettings?
    private var codec: VideoCodecChoice?
    private var fill: RGBColor?
    private var audio: [AudioTarget] = []

    init?(_ workflow: SavedWorkflow, settings: Settings) {
        switch workflow.output {
        case .organize: return nil
        case .jpeg, .heic, .webp:
            allowDownscale = settings.image.allowDownscale
            if workflow.output == .jpeg { fill = settings.image.customBackground }
        case .mp4, .mov:
            allowDownscale = settings.video.allowDownscale
            allowFrameRateReduction = settings.video.allowFrameRateReduction
            unpreservedStreams = settings.unpreservedStreams
        }
    }

    init(_ options: OperationOptions, settings: Settings) {
        outputMode = settings.outputMode
        permanentDelete = settings.permanentDelete
        unpreservedStreams = settings.unpreservedStreams
        switch options {
        case .image(let operation):
            var output = ImageSettings()
            let source = settings.image
            if case .compress = operation {
                allowDownscale = source.allowDownscale
                allowFrameRateReduction = source.allowFrameRateReduction
            }
            let format: ImageFormat? = if case .convert(let conversion) = operation { conversion.format } else { nil }
            if format == nil || format == .jpeg { output.jpegQuality = source.jpegQuality }
            if format == nil || format == .heic { output.heicQuality = source.heicQuality }
            if format == nil || format == .webp { output.webpQuality = source.webpQuality }
            if format == nil || format == .avif { output.avifQuality = source.avifQuality }
            if format == nil || format == .jxl { output.jxlQuality = source.jxlQuality }
            if format == nil || format == .gif { output.gifDithering = source.gifDithering }
            if format == nil || format == .svg { output.svgMode = source.svgMode }
            if format == .png { output.optimizePNGOnConvert = source.optimizePNGOnConvert }
            output.customBackground = source.customBackground
            image = output
        case .video(let operation):
            if case .compress = operation {
                allowDownscale = settings.video.allowDownscale
                allowFrameRateReduction = settings.video.allowFrameRateReduction
            }
            codec = settings.video.codec
            fill = settings.video.rotationFill
            audio = [.aac, .opus].map { AudioTarget.defaults(for: $0, settings: settings.audio) }
        case .audio(.convert(let format)):
            audio = [.defaults(for: format, settings: settings.audio)]
        case .audio(.normalize):
            audio = [.aac, .opus, .mp3, .ogg].map { AudioTarget.defaults(for: $0, settings: settings.audio) }
        default: break
        }
    }
}

enum QuickAction: Equatable {
    case operation(MenuEntry)
    case workflow(SavedWorkflow)
    case configured(MenuEntry, OperationOptions)

    var title: String {
        switch self {
        case .operation(let entry):
            ([MenuStrings.kind(entry.kind)] + entry.path).joined(separator: " › ")
        case .configured(let entry, let options):
            if entry.isCustom, let value = Self.customValue(options) {
                Self.operation(entry).title + " › " + value
            } else {
                Self.operation(entry).title
            }
        case .workflow(let workflow):
            String(localized: "Workflow") + " › " + workflow.name
        }
    }

    private static func customValue(_ options: OperationOptions) -> String? {
        func dimensions(_ width: Int?, _ height: Int?) -> String? {
            let unit = String(localized: "px")
            switch (width, height) {
            case (let width?, let height?): return "\(width) × \(height) \(unit)"
            case (let width?, nil): return String(localized: "Width") + " \(width) \(unit)"
            case (nil, let height?): return String(localized: "Height") + " \(height) \(unit)"
            case (nil, nil): return nil
            }
        }
        switch options {
        case .image(.resize(let resize)):
            switch resize.size {
            case .width(let width): return dimensions(width, nil)
            case .height(let height): return dimensions(nil, height)
            case .fit(let width, let height), .exact(let width, let height): return dimensions(width, height)
            case .longEdge(let edge): return String(format: String(localized: "Long Edge %lld px"), edge)
            case .percent(let percent): return percent.formatted(.number.grouping(.never)) + "%"
            }
        case .video(.resize(.size(let width, let height))):
            return dimensions(
                SizeChoice.pixelRange.contains(width) ? width : nil,
                SizeChoice.pixelRange.contains(height) ? height : nil)
        case .video(.resize(.percent(let percent))): return String(format: String(localized: "%lld%%"), percent)
        case .video(.resize(.lines(let lines))): return String(format: String(localized: "%lldp"), lines)
        case .image(.compress(let compression)):
            switch compression.goal {
            case .bytes(let bytes): return bytes.fileSize
            case .quality(let value): return String(format: String(localized: "%lld%%"), value)
            case .level(let level): return MenuStrings.preset(.imageCompress, "quality-" + level.rawValue)
            case .platform, .export: return nil
            }
        case .video(.compress(let compression)):
            switch compression.goal {
            case .bytes(let bytes): return bytes.fileSize
            case .quality(let value): return value.formatted(.percent)
            case .platform: return nil
            }
        case .audio(.compress(.targetBytes(let bytes))): return bytes.fileSize
        case .audio(.compress(.kilobits(let rate))): return String(localized: "\(rate) kbps")
        case .audio(.normalize(let target)): return target.formatted(.number.grouping(.never)) + " LUFS"
        case .image(.rotate(let degrees, _)), .video(.rotate(let degrees, _)):
            return degrees.formatted(.number.grouping(.never)) + "°"
        case .video(.frameRate(let rate)):
            return String(format: String(localized: "menu.preset.video.fps.value", defaultValue: "%lld fps"), rate)
        default: return nil
        }
    }

    private static let renameTerms = " 連番 连续编号 重命名 일련번호 이름변경 rename"

    func matches(_ query: String) -> Bool {
        if query.isEmpty { return true }
        var words = title
        switch self {
        case .operation(let entry), .configured(let entry, _):
            words += " › " + entry.op.rawValue
            if let preset = entry.preset, !MenuStrings.hasEditableValue(entry.op, preset) {
                words += " › " + preset
            }
            switch entry.op {
            case .folderRename: words += Self.renameTerms
            case .imageBackground, .videoBackground: words += " 背景 배경 background"
            default: break
            }
        case .workflow(let workflow):
            words +=
                workflow.output == .organize
                ? " ›" + Self.renameTerms : " › \(workflow.output.title) › \(workflow.megabytes)MB"
        }
        let compact = words.filter { !$0.isWhitespace }
        var terms: [String] = []
        for word in query.split(whereSeparator: \.isWhitespace) {
            if terms.last?.last?.isNumber == true, ["mb", "px", "fps", "lufs", "%", "°"].contains(word.lowercased()) {
                terms[terms.count - 1] += word
            } else {
                terms.append(String(word))
            }
        }
        return terms.allSatisfy { MenuStrings.contains($0, in: compact) }
    }

    static func choices(entries: [MenuEntry], workflows: [SavedWorkflow], inputs: [URL]) -> [Self] {
        let operations = MenuLayout.applicableEntries(entries, selection: inputs)
        var accepted: [FileKind?: Bool] = [:]
        return operations.map(Self.operation)
            + workflows.compactMap { workflow in
                let kind = workflow.output.inputKind
                let allowed = accepted[kind] ?? workflow.accepts(inputs)
                accepted[kind] = allowed
                return allowed ? Self.workflow(workflow) : nil
            }
    }

    func accepts(_ inputs: [URL]) -> Bool {
        switch self {
        case .workflow(let workflow): workflow.accepts(inputs)
        case .operation(let entry), .configured(let entry, _):
            MenuLayout.isApplicable(entry, selection: inputs)
                && inputs.allSatisfy {
                    let source = FileKind.classify(fileURL: $0)
                    return source.kind == entry.kind && source.format != entry.targetFormat
                }
        }
    }

    // Never retain paths, credentials or approvals.
    static func repeatable(
        _ request: OperationRequest, entries: [MenuEntry], settings: Settings, sourceEntry: MenuEntry? = nil
    ) -> Self? {
        guard request.omittedStreams.isEmpty else { return nil }
        switch (request.op, request.options) {
        case (.imageConvert, .image(.convert)), (.imageResize, .image(.resize)), (.imageCompress, .image(.compress)),
            (.imageRotate, .image(.rotate)), (.imageFlip, .image(.flip)), (.imageStripMetadata, .image(.stripMetadata)),
            (.imageHDRToSDR, .image(.hdrToSDR)), (.imageBackground, .image(.background)),
            (.videoConvert, .video(.convert)), (.videoResize, .video(.resize)), (.videoCompress, .video(.compress)),
            (.videoRotate, .video(.rotate)), (.videoFlip, .video(.flip)), (.videoFPS, .video(.frameRate)),
            (.audioConvert, .audio(.convert)), (.audioCompress, .audio(.compress)),
            (.audioNormalize, .audio(.normalize)),
            (.pdfCompress, .pdf(.compress)), (.pdfRotate, .pdf(.rotate)):
            break
        default: return nil
        }
        let candidates = entries.filter { $0.op == request.op && (sourceEntry?.matchesRepeatSlot($0) ?? true) }
        if let entry = candidates.first(where: {
            !$0.isCustom
                && OperationPlanner.options(for: $0.op, preset: $0.preset, settings: settings) == request.options
        }) {
            return .configured(entry, request.options)
        }
        guard let custom = candidates.first(where: \.isCustom) else { return nil }
        switch request.options {
        case .image(.compress(let value)):
            if case .platform = value.goal { return nil }
            if case .export = value.goal { return nil }
        case .video(.compress(let value)):
            if case .platform = value.goal { return nil }
        case .image(.resize), .video(.resize), .audio(.compress), .audio(.normalize),
            .image(.rotate), .video(.rotate), .video(.frameRate):
            break
        default: return nil
        }
        return .configured(custom, request.options)
    }
}
