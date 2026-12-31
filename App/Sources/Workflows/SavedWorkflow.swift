import Engine
import Foundation
import MenuCatalog

struct SavedWorkflow: Codable, Equatable, Identifiable, Sendable {
    enum Output: String, Codable, Sendable {
        case jpeg, heic, webp, mp4, mov, organize

        var isVideo: Bool { self == .mp4 || self == .mov }
        var inputKind: FileKind? { self == .organize ? nil : (isVideo ? .video : .image) }

        var title: String {
            switch self {
            case .webp: "WebP"
            case .organize: String(localized: "Sort by kind and number files")
            default: rawValue.uppercased()
            }
        }
    }

    static let videoHeights = [480, 720, 1080, 1440, 2160]

    var id = UUID()
    var name: String
    var output: Output = .jpeg
    var pixels = 1920
    var megabytes = 5
    var prefix = ""

    static func isValid(_ workflows: [SavedWorkflow]) -> Bool {
        Set(workflows.map(\.id)).count == workflows.count
            && Set(workflows.map { $0.name.lowercased() }).count == workflows.count
            && workflows.allSatisfy { workflow in
                !workflow.name.isEmpty && workflow.name.count <= 80 && !workflow.name.contains("/")
                    && workflow.name == workflow.name.trimmingCharacters(in: .whitespacesAndNewlines)
                    && (workflow.name + workflow.prefix).rangeOfCharacter(from: .controlCharacters) == nil
                    && (workflow.output.isVideo
                        ? videoHeights.contains(workflow.pixels) : MenuValues.pixelRange.contains(workflow.pixels))
                    && MenuValues.megabyteRange.contains(workflow.megabytes)
                    && (workflow.output == .organize || workflow.prefix.isEmpty)
                    && workflow.prefix.utf8.count <= 120 && !workflow.prefix.hasPrefix(".")
                    && !workflow.prefix.contains("/") && !workflow.prefix.contains(":")
            }
    }

    func accepts(_ inputs: [URL]) -> Bool {
        guard let first = inputs.first, inputs.allSatisfy({ $0.isFileURL && RequestPath.isValid($0.path) }),
            Set(inputs.map(\.path)).count == inputs.count
        else {
            return false
        }
        guard let kind = output.inputKind else {
            if first.hasDirectoryPath { return inputs.count == 1 }
            let parent = first.deletingLastPathComponent().path
            return inputs.allSatisfy {
                !$0.hasDirectoryPath && !$0.lastPathComponent.hasPrefix(".")
                    && $0.deletingLastPathComponent().path == parent
            }
        }
        return inputs.allSatisfy { FileKind(fileURL: $0) == kind }
    }

    func mediaPlan(inputs: [URL], settings: Settings) -> (request: OperationRequest, settings: Settings)? {
        guard output != .organize, Self.isValid([self]), accepts(inputs) else { return nil }
        var snapshot = settings
        snapshot.outputMode = .newFile
        var limits = MediaLimits()
        limits.formats = [output.rawValue]
        limits.maxWidth = output.isVideo ? pixels * 16 / 9 : pixels
        limits.maxHeight = pixels
        limits.maxBytes = Int64(megabytes) * MenuValues.bytesPerMegabyte
        let request: OperationRequest
        if output.isVideo {
            let preset = PlatformPreset(workflowID: id, name: name, video: limits)
            let compression = VideoCompression(
                goal: .platform(preset), allowsDownscale: settings.video.allowDownscale,
                allowsFrameRateReduction: settings.video.allowFrameRateReduction)
            request = OperationRequest(op: .videoCompress, options: .video(.compress(compression)), inputs: inputs)
        } else {
            let compression = ImageCompression(
                goal: .export(limits), allowsDownscale: settings.image.allowDownscale,
                allowsFrameRateReduction: settings.image.allowFrameRateReduction, stripsGPS: true)
            request = OperationRequest(op: .imageCompress, options: .image(.compress(compression)), inputs: inputs)
        }
        return (request, snapshot)
    }

    func organizationPlans(inputs: [URL], progress: (Double) -> Void) throws -> [OrganizationMovePlan] {
        guard output == .organize, Self.isValid([self]), accepts(inputs), let first = inputs.first else {
            throw EngineError.invalidInput(.unsupportedFileType)
        }
        let root = try OrganizationSafety.normalizedRoot(
            first.hasDirectoryPath ? first : first.deletingLastPathComponent())
        let sources =
            try first.hasDirectoryPath
            ? OrganizationSafety.candidates(in: root)
            : inputs.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard !sources.isEmpty else { throw EngineError.invalidInput(.emptyInput) }
        var counters: [String: Int] = [:]
        return try sources.enumerated().map { index, source in
            try Task.checkCancellation()
            let category = FileKind(fileURL: source).map(MenuStrings.kind) ?? String(localized: "Other Files")
            counters[category, default: 0] += 1
            let number = String(format: "%03ld", counters[category, default: 0])
            let suffix = source.pathExtension.isEmpty ? "" : "." + source.pathExtension
            let plan = try OrganizationMovePlan(
                root: root, source: source, category: category, proposedName: prefix + number + suffix)
            progress(Double(index + 1) / Double(sources.count))
            return plan
        }
    }

    static func organizationBatch(_ plans: [OrganizationMovePlan]) -> Batch {
        Batch(
            operation: .folderOrganize,
            items: plans.map { plan in
                WorkItem(inputs: [plan.source]) { context in
                    context.progress(1)
                    return .organize(plan)
                }
            })
    }
}
