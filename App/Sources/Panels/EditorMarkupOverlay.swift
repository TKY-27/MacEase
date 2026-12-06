import AppKit
import Engine
import SwiftUI

enum MarkupTool: CaseIterable {
    case select, redact, box, arrow, text

    var title: String {
        switch self {
        case .select: String(localized: "Select")
        case .redact: String(localized: "Redact")
        case .box: String(localized: "Box")
        case .arrow: String(localized: "Arrow")
        case .text: String(localized: "Text")
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .redact: "checkerboard.rectangle"
        case .box: "rectangle"
        case .arrow: "arrow.up.right"
        case .text: "textformat"
        }
    }
}

extension EditMark {
    var tool: MarkupTool {
        switch self {
        case .redaction: .redact
        case .shape: .box
        case .line: .arrow
        case .text: .text
        case .stroke: .box
        }
    }

    /// Strokes resize like shapes, by their bounds.
    var boxRect: EditCrop? {
        switch self {
        case .redaction(let rect, _), .shape(_, let rect, _, _): rect
        case .stroke(let stroke): stroke.bounds
        case .line, .text: nil
        }
    }

    var symbol: String {
        switch self {
        case .redaction(_, let style): style.symbol
        case .shape(.rectangle, _, _, _): "rectangle"
        case .shape(.ellipse, _, _, _): "circle"
        case .line(_, _, true, _, _): "arrow.up.right"
        case .line(_, _, false, _, _): "line.diagonal"
        case .text: "textformat"
        case .stroke(let stroke): stroke.ink.symbol
        }
    }

    func translated(dx: Double, dy: Double) -> EditMark {
        func clamp(_ value: Double, _ low: Double, _ high: Double) -> Double { min(max(value, low), high) }
        switch self {
        case .redaction(var rect, let style):
            rect.x = clamp(rect.x + dx, 0, 1 - rect.width)
            rect.y = clamp(rect.y + dy, 0, 1 - rect.height)
            return .redaction(rect: rect, style: style)
        case .shape(let shape, var rect, let color, let size):
            rect.x = clamp(rect.x + dx, 0, 1 - rect.width)
            rect.y = clamp(rect.y + dy, 0, 1 - rect.height)
            return .shape(shape, rect: rect, color: color, size: size)
        case .line(let from, let to, let arrowhead, let color, let size):
            let x = clamp(dx, -min(from.x, to.x), 1 - max(from.x, to.x))
            let y = clamp(dy, -min(from.y, to.y), 1 - max(from.y, to.y))
            return .line(
                from: EditPoint(x: from.x + x, y: from.y + y), to: EditPoint(x: to.x + x, y: to.y + y),
                arrowhead: arrowhead, color: color, size: size)
        case .text(let text, let at, let color, let size):
            return .text(
                text, at: EditPoint(x: clamp(at.x + dx, 0, 1), y: clamp(at.y + dy, 0, 1)), color: color, size: size)
        case .stroke(var stroke):
            let bounds = stroke.bounds
            let x = clamp(dx, -bounds.x, 1 - bounds.x - bounds.width)
            let y = clamp(dy, -bounds.y, 1 - bounds.y - bounds.height)
            stroke.points = stroke.points.map { EditPoint(x: $0.x + x, y: $0.y + y) }
            return .stroke(stroke)
        }
    }

    /// Text steps through sizes instead of scaling.
    func scaled(by factor: Double) -> EditMark {
        func scaledRect(_ rect: EditCrop) -> EditCrop {
            let width = min(1, max(MediaEditorModel.minimumOverlaySide, rect.width * factor))
            let height = min(1, max(MediaEditorModel.minimumOverlaySide, rect.height * factor))
            let x = min(max(0, rect.x + (rect.width - width) / 2), 1 - width)
            let y = min(max(0, rect.y + (rect.height - height) / 2), 1 - height)
            return EditCrop(x: x, y: y, width: width, height: height)
        }
        switch self {
        case .redaction(let rect, let style): return .redaction(rect: scaledRect(rect), style: style)
        case .shape(let shape, let rect, let color, let size):
            return .shape(shape, rect: scaledRect(rect), color: color, size: size)
        case .line(let from, let to, let arrowhead, let color, let size):
            let center = EditPoint(x: (from.x + to.x) / 2, y: (from.y + to.y) / 2)
            func scaled(_ point: EditPoint) -> EditPoint {
                EditPoint(
                    x: min(max(0, center.x + (point.x - center.x) * factor), 1),
                    y: min(max(0, center.y + (point.y - center.y) * factor), 1))
            }
            return .line(from: scaled(from), to: scaled(to), arrowhead: arrowhead, color: color, size: size)
        case .text(let text, let at, let color, let size):
            let sizes = MarkSize.allCases
            let index = sizes.firstIndex(of: size) ?? 0
            let next = min(max(0, index + (factor > 1 ? 1 : -1)), sizes.count - 1)
            return .text(text, at: at, color: color, size: sizes[next])
        case .stroke(let stroke):
            return .stroke(stroke.fitted(to: scaledRect(stroke.bounds)))
        }
    }
}

extension EditStroke {
    var bounds: EditCrop {
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        let left = xs.min() ?? 0
        let top = ys.min() ?? 0
        return EditCrop(x: left, y: top, width: (xs.max() ?? 0) - left, height: (ys.max() ?? 0) - top)
    }

    /// Moves points into `rect`, keeping proportions.
    func fitted(to rect: EditCrop) -> EditStroke {
        let old = bounds
        func map(_ value: Double, from start: Double, _ length: Double, to newStart: Double, _ newLength: Double)
            -> Double
        {
            let mapped = length > 0 ? newStart + (value - start) / length * newLength : value - start + newStart
            return min(max(0, mapped), 1)
        }
        var fitted = self
        fitted.points = points.map {
            EditPoint(
                x: map($0.x, from: old.x, old.width, to: rect.x, rect.width),
                y: map($0.y, from: old.y, old.height, to: rect.y, rect.height))
        }
        return fitted
    }
}

extension EditStroke.Ink {
    var title: String {
        switch self {
        case .pen: String(localized: "Pen")
        case .marker: String(localized: "Marker")
        case .pencil: String(localized: "Pencil")
        }
    }

    var symbol: String {
        switch self {
        case .pen: "pencil.tip"
        case .marker: "highlighter"
        case .pencil: "pencil"
        }
    }
}

extension RedactionStyle {
    var title: String {
        switch self {
        case .mosaic: String(localized: "Mosaic")
        case .blur: String(localized: "Blur")
        case .solid: String(localized: "Solid")
        }
    }

    var symbol: String {
        switch self {
        case .mosaic: "checkerboard.rectangle"
        case .blur: "aqi.medium"
        case .solid: "rectangle.fill"
        }
    }
}

extension MediaEditorModel {
    nonisolated static let minimumOverlaySide = 0.01
    static let overlayNudge = 0.01
    static let overlayLargeNudge = 0.1
    static let overlayScaleStep = 1.1
    static let overlayTextField = "overlay-text"
    private static let defaultOverlayRect = CGRect(x: 0.35, y: 0.4, width: 0.3, height: 0.2)
    private static let defaultArrow = (from: CGPoint(x: 0.38, y: 0.62), to: CGPoint(x: 0.62, y: 0.38))

    var markupOverlays: [EditOverlay] { isVideo ? values.overlays.map(\.overlay) : values.photo.overlays }
    var selectedOverlay: EditOverlay? { markupOverlays.first { $0.id == values.selectedOverlayID } }
    var selectedTimedOverlay: TimedOverlay? { values.overlays.first { $0.id == values.selectedOverlayID } }
    var canAddOverlay: Bool {
        !editingLocked && markupOverlays.count < EditOverlay.maximumCount && (!isVideo || timeline != nil)
    }

    /// Overlays drawn at the viewed frame.
    var visibleOverlayIDs: Set<UUID> {
        guard isVideo else { return Set(values.photo.overlays.map(\.id)) }
        guard let timeline else { return [] }
        return Set(timeline.overlays(at: hoverPosition ?? position).map(\.id))
    }

    func outputPoint(_ point: EditPoint) -> CGPoint {
        values.photo.geometry.outputPoint(point, canvas: sourceSize)
    }

    func canvasPoint(_ point: CGPoint, clamped: Bool = true) -> EditPoint {
        let mapped = values.photo.geometry.canvasPoint(point, canvas: sourceSize)
        guard clamped else { return mapped }
        return EditPoint(x: min(max(0, mapped.x), 1), y: min(max(0, mapped.y), 1))
    }

    /// Covers the dragged area when straightened.
    func canvasRect(fromOutput rect: CGRect) -> EditCrop? {
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ].map { canvasPoint($0) }
        let left = corners.map(\.x).min() ?? 0
        let top = corners.map(\.y).min() ?? 0
        let width = (corners.map(\.x).max() ?? 0) - left
        let height = (corners.map(\.y).max() ?? 0) - top
        guard width >= Self.minimumOverlaySide, height >= Self.minimumOverlaySide else { return nil }
        return EditCrop(x: left, y: top, width: width, height: height)
    }

    func newMark(_ tool: MarkupTool, outputRect rect: CGRect) -> EditMark? {
        switch tool {
        case .select: return nil
        case .redact: return canvasRect(fromOutput: rect).map { .redaction(rect: $0, style: redactionStyle) }
        case .box:
            return canvasRect(fromOutput: rect).map {
                .shape(.rectangle, rect: $0, color: markColor, size: markSize)
            }
        case .arrow:
            // Signed size keeps the drag direction.
            let mark = EditMark.line(
                from: canvasPoint(rect.origin),
                to: canvasPoint(CGPoint(x: rect.origin.x + rect.size.width, y: rect.origin.y + rect.size.height)),
                arrowhead: true, color: markColor, size: markSize)
            return (try? mark.validate()) == nil ? nil : mark
        case .text:
            return .text(
                String(localized: "Text"), at: canvasPoint(CGPoint(x: rect.midX, y: rect.midY)), color: markColor,
                size: markSize)
        }
    }

    /// The pointer-free way to create markup.
    func addDefaultOverlay(_ tool: MarkupTool) {
        let rect =
            tool == .arrow
            ? CGRect(
                x: Self.defaultArrow.from.x, y: Self.defaultArrow.from.y,
                width: Self.defaultArrow.to.x - Self.defaultArrow.from.x,
                height: Self.defaultArrow.to.y - Self.defaultArrow.from.y)
            : Self.defaultOverlayRect
        guard let mark = newMark(tool, outputRect: rect), let id = addOverlay(mark) else { return }
        if tool == .text { overlayTextFocusRequest = id }
    }

    @discardableResult
    func addOverlay(_ mark: EditMark, in interaction: EditorInteraction? = nil) -> UUID? {
        guard canAddOverlay, (try? mark.validate()) != nil else { return nil }
        let overlay = EditOverlay(mark: mark)
        if isVideo {
            guard let timeline else { return nil }
            let sourceIndex = timeline.segment(at: position).sourceIndex
            guard values.sources.indices.contains(sourceIndex) else { return nil }
            let duration = values.sources[sourceIndex].duration
            change(in: interaction) {
                $0.overlays.append(TimedOverlay(overlay: overlay, sourceIndex: sourceIndex, start: 0, end: duration))
                $0.selectedOverlayID = overlay.id
            }
        } else {
            change(in: interaction) {
                $0.photo.overlays.append(overlay)
                $0.selectedOverlayID = overlay.id
            }
        }
        return overlay.id
    }

    func updateOverlay(_ id: UUID, _ mark: EditMark, in interaction: EditorInteraction? = nil) {
        guard (try? mark.validate()) != nil else { return }
        change(in: interaction) { values in
            if let index = values.overlays.firstIndex(where: { $0.id == id }) {
                values.overlays[index].overlay.mark = mark
            }
            if let index = values.photo.overlays.firstIndex(where: { $0.id == id }) {
                values.photo.overlays[index].mark = mark
            }
        }
    }

    func deleteOverlay(_ id: UUID) {
        change { values in
            values.overlays.removeAll { $0.id == id }
            values.photo.overlays.removeAll { $0.id == id }
            if values.selectedOverlayID == id { values.selectedOverlayID = nil }
        }
    }

    /// Seeks to hidden overlays.
    func selectOverlay(_ id: UUID?) {
        guard !editingLocked else { return }
        if let id, !markupOverlays.contains(where: { $0.id == id }) { return }
        closeInteraction()
        values.selectedOverlayID = id
        guard let id, let timed = values.overlays.first(where: { $0.id == id }), !visibleOverlayIDs.contains(id),
            let first = timeline?.outputRanges(of: timed).first
        else { return }
        seek(first.lowerBound)
    }

    /// Nudges in screen directions.
    func nudgeOverlay(_ id: UUID, dx: Double, dy: Double) {
        guard let overlay = markupOverlays.first(where: { $0.id == id }) else { return }
        let origin = canvasPoint(CGPoint(x: 0.5, y: 0.5), clamped: false)
        let moved = canvasPoint(CGPoint(x: 0.5 + dx, y: 0.5 + dy), clamped: false)
        updateOverlay(id, overlay.mark.translated(dx: moved.x - origin.x, dy: moved.y - origin.y))
    }

    func scaleOverlay(_ id: UUID, by factor: Double) {
        guard let overlay = markupOverlays.first(where: { $0.id == id }) else { return }
        updateOverlay(id, overlay.mark.scaled(by: factor))
    }

    var canSetOverlayBoundary: Bool {
        guard !editingLocked, let timed = selectedTimedOverlay, let timeline else { return false }
        return timeline.segment(at: position).sourceIndex == timed.sourceIndex
    }

    /// Includes the frame at the playhead.
    func setOverlayBoundaryAtPlayhead(start: Bool) {
        guard canSetOverlayBoundary, let timed = selectedTimedOverlay, let timeline else { return }
        let segment = timeline.segment(at: position)
        guard let actor = source(for: segment) else { return }
        let seconds = timeline.sourceTime(at: position)
        let duration = values.sources[timed.sourceIndex].duration
        let predecessor = overlayBoundaryTask
        predecessor?.cancel()
        overlayBoundaryGeneration += 1
        let generation = overlayBoundaryGeneration
        overlayBoundaryTask = Task {
            defer { if overlayBoundaryGeneration == generation { overlayBoundaryTask = nil } }
            await predecessor?.value
            guard !Task.isCancelled, !editingLocked else { return }
            do {
                let frame = try await frameRange(at: seconds, segment: segment, source: actor)
                try Task.checkCancellation()
                guard !editingLocked, let index = values.overlays.firstIndex(where: { $0.id == timed.id }) else {
                    return
                }
                change { values in
                    if start {
                        values.overlays[index].start = frame.lowerBound
                        if values.overlays[index].end <= frame.lowerBound { values.overlays[index].end = duration }
                    } else {
                        values.overlays[index].end = frame.upperBound
                        if values.overlays[index].start >= frame.upperBound { values.overlays[index].start = 0 }
                    }
                }
            } catch is CancellationError { return } catch { if !closed { report(error) } }
        }
    }

    func setOverlayRange(_ id: UUID, start: Double, end: Double, in interaction: EditorInteraction? = nil) {
        guard start.isFinite, end.isFinite, start < end,
            let index = values.overlays.firstIndex(where: { $0.id == id })
        else { return }
        change(in: interaction) {
            $0.overlays[index].start = start
            $0.overlays[index].end = end
        }
    }

    func resizeBox(
        _ rect: EditCrop, horizontal: Int, vertical: Int, from origin: CGPoint, to destination: CGPoint
    ) -> EditCrop {
        let center = canvasPoint(CGPoint(x: 0.5, y: 0.5), clamped: false)
        let right = canvasPoint(CGPoint(x: 1, y: 0.5), clamped: false)
        let down = canvasPoint(CGPoint(x: 0.5, y: 1), clamped: false)
        let horizontalMapsToX =
            abs((right.x - center.x) * sourceSize.width)
            >= abs((right.y - center.y) * sourceSize.height)
        let xDirection = horizontalMapsToX ? right.x - center.x : down.x - center.x
        let yDirection = horizontalMapsToX ? down.y - center.y : right.y - center.y
        let xEdge = (horizontalMapsToX ? horizontal : vertical) * (xDirection < 0 ? -1 : 1)
        let yEdge = (horizontalMapsToX ? vertical : horizontal) * (yDirection < 0 ? -1 : 1)
        let initial = canvasPoint(origin, clamped: false)
        let current = canvasPoint(destination, clamped: false)
        let point = EditPoint(
            x: (xEdge < 0 ? rect.x : rect.x + rect.width) + current.x - initial.x,
            y: (yEdge < 0 ? rect.y : rect.y + rect.height) + current.y - initial.y)
        return resizedMarkupRect(rect, horizontal: xEdge, vertical: yEdge, to: point)
    }

    func overlayName(_ overlay: EditOverlay) -> String {
        // Redactions share one count across styles.
        func counter(_ mark: EditMark) -> String {
            switch mark {
            case .redaction: "redaction"
            case .stroke: "stroke"
            default: mark.symbol
            }
        }
        let number =
            markupOverlays.prefix { $0.id != overlay.id }.filter { counter($0.mark) == counter(overlay.mark) }.count
            + 1
        switch overlay.mark {
        case .redaction(_, .mosaic): return String(localized: "Mosaic region \(number)")
        case .redaction(_, .blur): return String(localized: "Blur region \(number)")
        case .redaction(_, .solid): return String(localized: "Solid region \(number)")
        case .shape(.rectangle, _, _, _): return String(localized: "Box \(number)")
        case .shape(.ellipse, _, _, _): return String(localized: "Ellipse \(number)")
        case .line(_, _, true, _, _): return String(localized: "Arrow \(number)")
        case .line(_, _, false, _, _): return String(localized: "Line \(number)")
        case .text: return String(localized: "Text \(number)")
        case .stroke: return String(localized: "Drawing \(number)")
        }
    }

    func overlayDescription(_ overlay: EditOverlay) -> String {
        func percent(_ value: Double) -> String { value.formatted(.percent.precision(.fractionLength(0))) }
        switch overlay.mark {
        case .redaction(let rect, _), .shape(_, let rect, _, _):
            return String(
                localized:
                    "Left \(percent(rect.x)), top \(percent(rect.y)), width \(percent(rect.width)), height \(percent(rect.height))"
            )
        case .line(let from, let to, _, _, _):
            return String(
                localized: "From \(percent(from.x)), \(percent(from.y)) to \(percent(to.x)), \(percent(to.y))")
        case .text(let text, let at, _, _):
            return String(localized: "“\(text)” at \(percent(at.x)), \(percent(at.y))")
        case .stroke(let stroke):
            return "\(stroke.ink.title), \(stroke.color.title)"
        }
    }
}

/// Edits markup directly on the preview.
struct EditorMarkupOverlay: View {
    @Bindable var model: MediaEditorModel
    @State private var drag: MarkupDrag?
    @State private var hover: CGPoint?
    private static let createThreshold = 3.0
    private static let handleRadius = 4.5
    private static let handleHitRadius = 10.0
    private static let lineHitDistance = 8.0
    private static let dash: [CGFloat] = [4, 3]

    struct Handle: Equatable {
        let x: Int
        let y: Int
        static let all = [-1, 0, 1].flatMap { x in [-1, 0, 1].map { Handle(x: x, y: $0) } }.filter {
            $0.x != 0 || $0.y != 0
        }
    }

    enum Target {
        case handle(UUID, EditCrop, Handle, CGPoint)
        case endpoint(UUID, EditMark, from: Bool)
        case body(UUID, EditMark)
        case empty
    }

    private enum MarkupDrag {
        case pending(CGPoint)
        case creating(UUID, CGPoint, EditorInteraction)
        case moving(UUID, EditMark, EditPoint, EditorInteraction)
        case resizing(UUID, EditCrop, Handle, CGPoint, EditorInteraction)
        case endpoint(UUID, EditMark, from: Bool, EditorInteraction)
        case ignored

        var interaction: EditorInteraction? {
            switch self {
            case .creating(_, _, let token), .moving(_, _, _, let token), .resizing(_, _, _, _, let token),
                .endpoint(_, _, _, let token):
                token
            case .pending, .ignored: nil
            }
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let visible = model.visibleOverlayIDs
            let candidates = shownOverlays
            ZStack(alignment: .topLeading) {
                Color.clear.contentShape(Rectangle())
                    .gesture(gesture(size: size))
                    .onContinuousHover { phase in
                        if case .active(let point) = phase { hover = point } else { hover = nil }
                    }
                    .pointerStyle(pointerStyle(size: size))
                    .accessibilityHidden(true)
                Canvas { context, _ in
                    for overlay in candidates {
                        draw(overlay, hidden: !visible.contains(overlay.id), in: &context, size: size)
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                ForEach(candidates, id: \.id) { overlay in
                    accessibilityElement(overlay, size: size)
                }
            }
        }
        .onDisappear {
            if let token = drag?.interaction { model.endInteraction(token) }
            drag = nil
        }
    }

    private var shownOverlays: [EditOverlay] {
        let visible = model.visibleOverlayIDs
        return model.markupOverlays.filter { visible.contains($0.id) || $0.id == model.values.selectedOverlayID }
    }

    private func viewPoint(_ point: EditPoint, _ size: CGSize) -> CGPoint {
        let output = model.outputPoint(point)
        return CGPoint(x: output.x * size.width, y: output.y * size.height)
    }

    private func normalized(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: point.x / max(1, size.width), y: point.y / max(1, size.height))
    }

    private func corners(_ rect: EditCrop) -> [EditPoint] {
        [
            EditPoint(x: rect.x, y: rect.y), EditPoint(x: rect.x + rect.width, y: rect.y),
            EditPoint(x: rect.x + rect.width, y: rect.y + rect.height), EditPoint(x: rect.x, y: rect.y + rect.height),
        ]
    }

    private func handlePoint(_ handle: Handle, _ rect: EditCrop) -> EditPoint {
        EditPoint(
            x: rect.x + Double(handle.x + 1) / 2 * rect.width, y: rect.y + Double(handle.y + 1) / 2 * rect.height)
    }

    private func textFrame(_ text: String, at point: EditPoint, size markSize: MarkSize, _ size: CGSize) -> CGRect {
        let font = NSFont.systemFont(ofSize: min(size.width, size.height) * markSize.fontFraction, weight: .heavy)
        let measured = NSAttributedString(
            string: text.trimmingCharacters(in: .whitespacesAndNewlines), attributes: [.font: font]
        ).size()
        let center = viewPoint(point, size)
        return CGRect(
            x: center.x - measured.width / 2, y: center.y - measured.height / 2, width: measured.width,
            height: measured.height
        ).insetBy(dx: -4, dy: -2)
    }

    /// Engine boxes are upright around transformed corners.
    private func boxBounds(_ rect: EditCrop, _ size: CGSize) -> CGRect {
        let points = corners(rect).map { viewPoint($0, size) }
        let left = points.map(\.x).min() ?? 0
        let top = points.map(\.y).min() ?? 0
        return CGRect(
            x: left, y: top, width: (points.map(\.x).max() ?? 0) - left, height: (points.map(\.y).max() ?? 0) - top)
    }

    private func handleLocation(_ handle: Handle, _ mark: EditMark, _ size: CGSize) -> CGPoint? {
        switch mark {
        case .redaction(let rect, _): return viewPoint(handlePoint(handle, rect), size)
        case .shape, .stroke:
            guard let rect = mark.boxRect else { return nil }
            let bounds = boxBounds(rect, size)
            return CGPoint(
                x: bounds.minX + Double(handle.x + 1) / 2 * bounds.width,
                y: bounds.minY + Double(handle.y + 1) / 2 * bounds.height)
        case .line, .text: return nil
        }
    }

    private func outline(_ mark: EditMark, _ size: CGSize) -> Path {
        switch mark {
        case .shape(.rectangle, let rect, _, _):
            return Path(boxBounds(rect, size))
        case .shape(.ellipse, let rect, _, _):
            return Path(ellipseIn: boxBounds(rect, size))
        case .redaction(let rect, _):
            return Path { path in
                path.addLines(corners(rect).map { viewPoint($0, size) }); path.closeSubpath()
            }
        case .line(let from, let to, _, _, _):
            return Path { path in
                path.move(to: viewPoint(from, size))
                path.addLine(to: viewPoint(to, size))
            }
        case .text(let text, let at, _, let markSize):
            return Path(textFrame(text, at: at, size: markSize, size))
        case .stroke(let stroke):
            return Path(boxBounds(stroke.bounds, size))
        }
    }

    private func draw(_ overlay: EditOverlay, hidden: Bool, in context: inout GraphicsContext, size: CGSize) {
        let selected = overlay.id == model.values.selectedOverlayID
        let path = outline(overlay.mark, size)
        let dash = selected && !hidden ? [] : Self.dash
        let outlined =
            switch overlay.mark {
            case .redaction: true
            case .shape, .text, .stroke: selected || hidden
            case .line: hidden
            }
        if outlined {
            // Dark halo keeps lines visible.
            context.stroke(
                path, with: .color(.black.opacity(selected ? 0.55 : 0.35)),
                style: StrokeStyle(lineWidth: selected ? 3 : 2, dash: dash))
            context.stroke(
                path, with: .color(.white.opacity(selected ? 1 : 0.75)),
                style: StrokeStyle(lineWidth: selected ? 1.5 : 1, dash: dash))
        }
        guard selected else { return }
        let points: [CGPoint]
        switch overlay.mark {
        case .redaction, .shape, .stroke:
            points = Handle.all.compactMap { handleLocation($0, overlay.mark, size) }
        case .line(let from, let to, _, _, _): points = [viewPoint(from, size), viewPoint(to, size)]
        case .text: points = []
        }
        for point in points {
            let dot = Path(
                ellipseIn: CGRect(
                    x: point.x - Self.handleRadius, y: point.y - Self.handleRadius, width: Self.handleRadius * 2,
                    height: Self.handleRadius * 2))
            context.fill(dot, with: .color(.white))
            context.stroke(dot, with: .color(.black.opacity(0.6)), lineWidth: 1)
        }
    }

    private func hits(_ mark: EditMark, _ point: CGPoint, _ size: CGSize) -> Bool {
        switch mark {
        case .redaction, .text: return outline(mark, size).contains(point)
        case .shape(_, let rect, _, _): return Path(boxBounds(rect, size)).contains(point)
        case .line(let from, let to, _, _, let markSize):
            return Self.distance(from: point, to: viewPoint(from, size), viewPoint(to, size))
                <= max(Self.lineHitDistance, min(size.width, size.height) * markSize.strokeFraction)
        case .stroke(let stroke):
            let tolerance = max(
                Self.lineHitDistance,
                min(size.width, size.height) * stroke.size.strokeFraction * (stroke.ink == .marker ? 1.5 : 0.5))
            let points = stroke.points.map { viewPoint($0, size) }
            guard let first = points.first else { return false }
            return zip(points, points.dropFirst()).contains { Self.distance(from: point, to: $0, $1) <= tolerance }
                || hypot(point.x - first.x, point.y - first.y) <= tolerance
        }
    }

    static func distance(from point: CGPoint, to start: CGPoint, _ end: CGPoint) -> CGFloat {
        let dx = end.x - start.x
        let dy = end.y - start.y
        let length = max(0.001, dx * dx + dy * dy)
        let t = min(1, max(0, ((point.x - start.x) * dx + (point.y - start.y) * dy) / length))
        return hypot(point.x - (start.x + t * dx), point.y - (start.y + t * dy))
    }

    func target(at point: CGPoint, size: CGSize) -> Target {
        if let selected = model.selectedOverlay {
            switch selected.mark {
            case .redaction, .shape, .stroke:
                guard let rect = selected.mark.boxRect else { break }
                for handle in Handle.all {
                    guard let location = handleLocation(handle, selected.mark, size) else { continue }
                    if hypot(location.x - point.x, location.y - point.y) <= Self.handleHitRadius {
                        return .handle(selected.id, rect, handle, location)
                    }
                }
            case .line(let from, let to, _, _, _):
                for (isFrom, end) in [(false, to), (true, from)] {
                    let location = viewPoint(end, size)
                    if hypot(location.x - point.x, location.y - point.y) <= Self.handleHitRadius {
                        return .endpoint(selected.id, selected.mark, from: isFrom)
                    }
                }
            case .text: break
            }
            if hits(selected.mark, point, size) { return .body(selected.id, selected.mark) }
        }
        if let overlay = shownOverlays.last(where: { hits($0.mark, point, size) }) {
            return .body(overlay.id, overlay.mark)
        }
        return .empty
    }

    private func pointerStyle(size: CGSize) -> PointerStyle {
        if case .moving = drag { return .grabActive }
        guard let hover else { return .default }
        switch target(at: hover, size: size) {
        case .handle(_, let rect, _, let location):
            let center = viewPoint(EditPoint(x: rect.x + rect.width / 2, y: rect.y + rect.height / 2), size)
            return .frameResize(position: Self.resizePosition(location, around: center))
        case .endpoint: return .rectSelection
        case .body: return .grabIdle
        case .empty:
            switch model.markupTool {
            case .select: return .default
            case .text: return .horizontalText
            case .redact, .box, .arrow: return .rectSelection
            }
        }
    }

    private static func resizePosition(_ point: CGPoint, around center: CGPoint) -> FrameResizePosition {
        let tolerance = 1.0
        let horizontal = point.x < center.x - tolerance ? -1 : point.x > center.x + tolerance ? 1 : 0
        let vertical = point.y < center.y - tolerance ? -1 : point.y > center.y + tolerance ? 1 : 0
        switch (horizontal, vertical) {
        case (-1, -1): return .topLeading
        case (1, -1): return .topTrailing
        case (-1, 1): return .bottomLeading
        case (1, 1): return .bottomTrailing
        case (-1, _): return .leading
        case (1, _): return .trailing
        case (_, -1): return .top
        default: return .bottom
        }
    }

    private func gesture(size: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { value in
                if drag == nil { drag = begin(at: value.startLocation, size: size) }
                update(to: value.location, size: size)
            }
            .onEnded { value in
                finish(at: value.location, size: size)
            }
    }

    private func begin(at point: CGPoint, size: CGSize) -> MarkupDrag {
        switch target(at: point, size: size) {
        case .handle(let id, let rect, let handle, let location):
            let token = model.beginInteraction()
            return .resizing(id, rect, handle, normalized(location, size), token)
        case .endpoint(let id, let mark, let from):
            let token = model.beginInteraction()
            return .endpoint(id, mark, from: from, token)
        case .body(let id, let mark):
            if model.values.selectedOverlayID != id { model.selectOverlay(id) }
            let token = model.beginInteraction()
            return .moving(id, mark, model.canvasPoint(normalized(point, size), clamped: false), token)
        case .empty:
            if model.markupTool == .select {
                model.selectOverlay(nil)
                return .ignored
            }
            return .pending(point)
        }
    }

    private func outputRect(from start: CGPoint, to end: CGPoint, size: CGSize) -> CGRect {
        let a = normalized(start, size)
        let b = normalized(end, size)
        return model.markupTool == .arrow
            ? CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
            : CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    private func update(to point: CGPoint, size: CGSize) {
        switch drag {
        case .pending(let start):
            guard model.markupTool != .text, hypot(point.x - start.x, point.y - start.y) >= Self.createThreshold,
                let mark = model.newMark(model.markupTool, outputRect: outputRect(from: start, to: point, size: size))
            else { return }
            let token = model.beginInteraction()
            if let id = model.addOverlay(mark, in: token) {
                drag = .creating(id, start, token)
            } else {
                model.endInteraction(token)
                drag = .ignored
            }
        case .creating(let id, let start, let token):
            if let mark = model.newMark(model.markupTool, outputRect: outputRect(from: start, to: point, size: size)) {
                model.updateOverlay(id, mark, in: token)
            }
        case .moving(let id, let mark, let origin, let token):
            let current = model.canvasPoint(normalized(point, size), clamped: false)
            model.updateOverlay(id, mark.translated(dx: current.x - origin.x, dy: current.y - origin.y), in: token)
        case .resizing(let id, let rect, let handle, let origin, let token):
            guard let overlay = model.markupOverlays.first(where: { $0.id == id }) else { return }
            switch overlay.mark {
            case .redaction(_, let style):
                let resized = resizedMarkupRect(
                    rect, horizontal: handle.x, vertical: handle.y, to: model.canvasPoint(normalized(point, size)))
                model.updateOverlay(id, .redaction(rect: resized, style: style), in: token)
            case .shape(let shape, _, let color, let markSize):
                let resized = model.resizeBox(
                    rect, horizontal: handle.x, vertical: handle.y, from: origin, to: normalized(point, size))
                model.updateOverlay(id, .shape(shape, rect: resized, color: color, size: markSize), in: token)
            case .stroke(let stroke):
                let resized = model.resizeBox(
                    rect, horizontal: handle.x, vertical: handle.y, from: origin, to: normalized(point, size))
                model.updateOverlay(id, .stroke(stroke.fitted(to: resized)), in: token)
            case .line, .text: break
            }
        case .endpoint(let id, let mark, let from, let token):
            guard case .line(let start, let end, let arrowhead, let color, let markSize) = mark else { return }
            let moved = model.canvasPoint(normalized(point, size))
            model.updateOverlay(
                id,
                .line(
                    from: from ? moved : start, to: from ? end : moved, arrowhead: arrowhead, color: color,
                    size: markSize), in: token)
        case .ignored, .none: break
        }
    }

    private func finish(at point: CGPoint, size: CGSize) {
        switch drag {
        case .pending(let start):
            if model.markupTool == .text,
                let mark = model.newMark(.text, outputRect: CGRect(origin: normalized(start, size), size: .zero)),
                let id = model.addOverlay(mark)
            {
                model.overlayTextFocusRequest = id
            } else {
                model.selectOverlay(nil)
            }
        case .creating(_, _, let token), .moving(_, _, _, let token), .resizing(_, _, _, _, let token),
            .endpoint(_, _, _, let token):
            model.endInteraction(token)
        case .ignored, .none: break
        }
        drag = nil
    }

    private func accessibilityElement(_ overlay: EditOverlay, size: CGSize) -> some View {
        let frame = outline(overlay.mark, size).boundingRect.insetBy(dx: -4, dy: -4)
        let id = overlay.id
        let step = MediaEditorModel.overlayNudge
        return Color.clear
            .frame(width: max(1, frame.width), height: max(1, frame.height))
            .position(x: frame.midX, y: frame.midY)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(Text(model.overlayName(overlay)))
            .accessibilityValue(Text(model.overlayDescription(overlay)))
            .accessibilityAddTraits(id == model.values.selectedOverlayID ? [.isSelected] : [])
            .accessibilityAction { model.selectOverlay(id) }
            .accessibilityAction(named: Text("Move Left")) { model.nudgeOverlay(id, dx: -step, dy: 0) }
            .accessibilityAction(named: Text("Move Right")) { model.nudgeOverlay(id, dx: step, dy: 0) }
            .accessibilityAction(named: Text("Move Up")) { model.nudgeOverlay(id, dx: 0, dy: -step) }
            .accessibilityAction(named: Text("Move Down")) { model.nudgeOverlay(id, dx: 0, dy: step) }
            .accessibilityAction(named: Text("Make Larger")) {
                model.scaleOverlay(id, by: MediaEditorModel.overlayScaleStep)
            }
            .accessibilityAction(named: Text("Make Smaller")) {
                model.scaleOverlay(id, by: 1 / MediaEditorModel.overlayScaleStep)
            }
            .accessibilityAction(named: Text("Delete")) { model.deleteOverlay(id) }
    }
}

private func resizedMarkupRect(
    _ rect: EditCrop, horizontal: Int, vertical: Int, to point: EditPoint
) -> EditCrop {
    let minimum = MediaEditorModel.minimumOverlaySide
    var left = rect.x
    var right = rect.x + rect.width
    var top = rect.y
    var bottom = rect.y + rect.height
    if horizontal < 0 { left = min(point.x, right - minimum) }
    if horizontal > 0 { right = max(point.x, left + minimum) }
    if vertical < 0 { top = min(point.y, bottom - minimum) }
    if vertical > 0 { bottom = max(point.y, top + minimum) }
    left = max(0, left)
    top = max(0, top)
    return EditCrop(x: left, y: top, width: min(1, right) - left, height: min(1, bottom) - top)
}
