import CoreImage
import Engine
import SwiftUI
import os

/// What the style tiles show, styles aside.
enum StyleThumbnailSubject: Hashable {
    case photo(URL, ImageEdit)
    case frame(UUID, VideoEdit, MediaAdjustments)
}

extension MediaEditorModel {
    /// Two tiles across a wide inspector.
    static let styleThumbnailPixels = 320
    /// About 1.8 MB each.
    private static let cachedStyleThumbnailSets = 4

    var styleThumbnailSubject: StyleThumbnailSubject? {
        guard ready else { return nil }
        if isVideo {
            guard let segment = selectedSegment else { return nil }
            var edit = values.video
            edit.overlays.removeAll { $0.overlay.mark.isAnnotation }
            // The tiles apply adjustments themselves.
            edit.segments = edit.segments?.map { segment in
                var plain = segment
                plain.adjustments = MediaAdjustments()
                return plain
            }
            return .frame(segment.id, edit, Self.unstyled(segment.adjustments))
        }
        guard !loadingPhoto, photoSource != nil else { return nil }
        var edit = values.photo
        edit.overlays.removeAll { $0.mark.isAnnotation }
        edit.adjustments = Self.unstyled(edit.adjustments)
        return .photo(url, edit)
    }

    private static func unstyled(_ adjustments: MediaAdjustments) -> MediaAdjustments {
        var plain = adjustments
        plain.style = .original
        plain.styleIntensity = 1
        return plain
    }

    var styleThumbnails: [MediaStyle: CGImage] {
        guard let subject = styleThumbnailSubject else { return [:] }
        return styleThumbnailCache.last { $0.subject == subject }?.images ?? [:]
    }

    /// Runs per subject; SwiftUI cancels stale ones.
    func loadStyleThumbnails() async {
        guard let subject = styleThumbnailSubject, !styleThumbnailCache.contains(where: { $0.subject == subject })
        else { return }
        do {
            let base: CGImage
            let adjustments: MediaAdjustments
            switch subject {
            case .photo(_, let edit):
                guard let photoSource else { return }
                base = try await photoSource.thumbnail(edit, maximumDimension: Self.styleThumbnailPixels)
                adjustments = edit.adjustments
            case .frame(let segmentID, let edit, let frameAdjustments):
                guard let videoSource, let segment = edit.segments?.first(where: { $0.id == segmentID }) else { return }
                let frames = try await videoSource.frames(
                    at: [segment.start], width: Self.styleThumbnailPixels, edit: edit, segmentID: segmentID,
                    omissions: consents)
                guard let frame = frames.first else { throw EngineError.decodeFailed("style thumbnail frame") }
                base = frame
                adjustments = frameAdjustments
            }
            let rendered = try await Self.styled(base, adjustments: adjustments)
            styleThumbnailCache.append((subject, rendered))
            if styleThumbnailCache.count > Self.cachedStyleThumbnailSets { styleThumbnailCache.removeFirst() }
        } catch is CancellationError {
            return
        } catch {
            Logger(category: "editor").error("Style thumbnails failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    nonisolated private static let thumbnailContext = CIContext(options: [.cacheIntermediates: false])

    /// Every style at full intensity, off-main.
    @concurrent
    private static func styled(_ base: CGImage, adjustments: MediaAdjustments) async throws -> [MediaStyle: CGImage] {
        let context = thumbnailContext
        let source = CIImage(cgImage: base)
        var images: [MediaStyle: CGImage] = [:]
        for style in MediaStyle.allCases {
            try Task.checkCancellation()
            var styled = adjustments
            styled.style = style
            let image = styled.applying(to: source)
            guard
                let rendered = context.createCGImage(
                    image, from: source.extent, format: .RGBA8,
                    colorSpace: base.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB))
            else { throw EngineError.encodeFailed("style thumbnail") }
            images[style] = rendered
        }
        return images
    }
}

/// Styles as live tiles.
struct EditorStyleGrid: View {
    @Bindable var model: MediaEditorModel
    @Environment(\.colorSchemeContrast) private var contrast
    private static let tileAspect = 4.0 / 3.0

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 2), spacing: 10) {
            ForEach(MediaStyle.allCases, id: \.self, content: tile)
        }
        .task(id: model.styleThumbnailSubject) { await model.loadStyleThumbnails() }
    }

    private func tile(_ style: MediaStyle) -> some View {
        let selected = model.adjustments.style == style
        return Button {
            model.adjustmentBinding(\.style).wrappedValue = style
        } label: {
            VStack(spacing: 4) {
                Color(nsColor: .quaternaryLabelColor)
                    .aspectRatio(Self.tileAspect, contentMode: .fit)
                    .overlay {
                        if let image = model.styleThumbnails[style] {
                            Image(decorative: image, scale: 1)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                // Another picture's tiles never linger.
                                .transition(.asymmetric(insertion: .opacity, removal: .identity))
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6)
                            .strokeBorder(
                                selected
                                    ? Color.accentColor : Color.primary.opacity(contrast == .increased ? 0.5 : 0.12),
                                lineWidth: selected ? 3 : 1)
                    }
                    .animation(.easeOut(duration: 0.2), value: model.styleThumbnails[style] == nil)
                    .accessibilityIgnoresInvertColors()
                Text(style.editorTitle)
                    .font(.caption)
                    .fontWeight(selected ? .semibold : .regular)
                    .foregroundStyle(selected ? .primary : .secondary)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(style.editorTitle))
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}
