import AppKit
import Engine

enum MarkupTool: CaseIterable {
    case select, pen, marker, pencil, eraser, redact

    var title: String {
        switch self {
        case .select: String(localized: "Select")
        case .pen, .marker, .pencil: ink?.title ?? ""
        case .eraser: String(localized: "Eraser")
        case .redact: String(localized: "Redact")
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .pen, .marker, .pencil: ink?.symbol ?? ""
        case .eraser: "eraser"
        case .redact: "checkerboard.rectangle"
        }
    }

    /// Plain key that selects the tool.
    var key: Character {
        switch self {
        case .select: "v"
        case .pen: "p"
        case .marker: "h"
        case .pencil: "n"
        case .eraser: "e"
        case .redact: "x"
        }
    }

    var ink: EditStroke.Ink? {
        switch self {
        case .pen: .pen
        case .marker: .marker
        case .pencil: .pencil
        case .select, .eraser, .redact: nil
        }
    }
}

enum MarkupInsertion: CaseIterable {
    case text, rectangle, ellipse, line, arrow, redaction

    var title: String {
        switch self {
        case .text: String(localized: "Text")
        case .rectangle: String(localized: "Rectangle")
        case .ellipse: String(localized: "Ellipse")
        case .line: String(localized: "Line")
        case .arrow: String(localized: "Arrow")
        case .redaction: String(localized: "Redaction")
        }
    }

    var symbol: String {
        switch self {
        case .text: "textformat"
        case .rectangle: "rectangle"
        case .ellipse: "circle"
        case .line: "line.diagonal"
        case .arrow: "arrow.up.right"
        case .redaction: "checkerboard.rectangle"
        }
    }
}

struct InkStyle: Equatable {
    var color: MarkColor
    var size: MarkSize
    var opacity: Double

    func viewWidth(for ink: EditStroke.Ink, in size: CGSize) -> CGFloat {
        ink.width(self.size, shortSide: min(size.width, size.height))
    }

    static let defaults: [EditStroke.Ink: InkStyle] = [
        .pen: InkStyle(color: .black, size: .medium, opacity: 1),
        .marker: InkStyle(color: .yellow, size: .large, opacity: 0.5),
        .pencil: InkStyle(color: MarkColor(red: 0.25, green: 0.25, blue: 0.25), size: .small, opacity: 1),
    ]
}

extension EditMark {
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

    var color: MarkColor? {
        switch self {
        case .redaction: nil
        case .shape(_, _, let color, _), .line(_, _, _, let color, _), .text(_, _, let color, _): color
        case .stroke(let stroke): stroke.color
        }
    }

    var size: MarkSize? {
        switch self {
        case .redaction: nil
        case .shape(_, _, _, let size), .line(_, _, _, _, let size), .text(_, _, _, let size): size
        case .stroke(let stroke): stroke.size
        }
    }

    func with(color: MarkColor) -> EditMark? {
        switch self {
        case .redaction: return nil
        case .shape(let shape, let rect, _, let size): return .shape(shape, rect: rect, color: color, size: size)
        case .line(let from, let to, let head, _, let size):
            return .line(from: from, to: to, arrowhead: head, color: color, size: size)
        case .text(let text, let at, _, let size): return .text(text, at: at, color: color, size: size)
        case .stroke(var stroke):
            stroke.color = color
            return .stroke(stroke)
        }
    }

    func with(size: MarkSize) -> EditMark? {
        switch self {
        case .redaction: return nil
        case .shape(let shape, let rect, let color, _): return .shape(shape, rect: rect, color: color, size: size)
        case .line(let from, let to, let head, let color, _):
            return .line(from: from, to: to, arrowhead: head, color: color, size: size)
        case .text(let text, let at, let color, _): return .text(text, at: at, color: color, size: size)
        case .stroke(var stroke):
            stroke.size = size
            return .stroke(stroke)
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
            // Arrows stop shrinking at their shortest length.
            guard EditOverlay.isLongEnough(from: scaled(from), to: scaled(to)) else { return self }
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
    static let largeNudgeImagePoints = 10.0
    static let overlayScaleStep = 1.1
    static let overlayTextField = "overlay-text"
    /// Fractions of the visible image.
    private static let defaultOverlaySize = CGSize(width: 0.3, height: 0.2)
    private static let defaultArrowReach = 0.12
    private static let markupStyleSettle = Duration.milliseconds(600)
    /// View points; well under a screen pixel.
    private static let inkTolerance = 0.25

    var markupOverlays: [EditOverlay] { isVideo ? values.overlays.map(\.overlay) : values.photo.overlays }
    var selectedOverlay: EditOverlay? { markupOverlays.first { $0.id == values.selectedOverlayID } }
    /// Back to front.
    var selectedOverlays: [EditOverlay] { markupOverlays.filter { values.selectedOverlayIDs.contains($0.id) } }
    /// Selected items the current tool may change.
    var editableSelection: [EditOverlay] { selectedOverlays.filter(toolReaches) }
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

    func canvasRect(fromOutput rect: CGRect) -> EditCrop? {
        let bounds = canvasBounds(fromOutput: rect)
        guard bounds.width >= Self.minimumOverlaySide, bounds.height >= Self.minimumOverlaySide else { return nil }
        return bounds
    }

    /// Covers the dragged area when straightened.
    private func canvasBounds(fromOutput rect: CGRect) -> EditCrop {
        let corners = [
            CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
            CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY),
        ].map { canvasPoint($0) }
        let left = corners.map(\.x).min() ?? 0
        let top = corners.map(\.y).min() ?? 0
        return EditCrop(
            x: left, y: top, width: (corners.map(\.x).max() ?? 0) - left, height: (corners.map(\.y).max() ?? 0) - top)
    }

    func newRedaction(outputRect rect: CGRect) -> EditMark? {
        canvasRect(fromOutput: rect).map { .redaction(rect: $0, style: redactionStyle) }
    }

    /// The palette's "+" menu; also pointer-free.
    func insert(_ insertion: MarkupInsertion) {
        let visible = markupVisibleRect
        let rect = CGRect(
            x: visible.midX - visible.width * Self.defaultOverlaySize.width / 2,
            y: visible.midY - visible.height * Self.defaultOverlaySize.height / 2,
            width: visible.width * Self.defaultOverlaySize.width,
            height: visible.height * Self.defaultOverlaySize.height)
        let reach = CGSize(
            width: visible.width * Self.defaultArrowReach, height: visible.height * Self.defaultArrowReach)
        let from = canvasPoint(CGPoint(x: visible.midX - reach.width, y: visible.midY + reach.height))
        let to = canvasPoint(CGPoint(x: visible.midX + reach.width, y: visible.midY - reach.height))
        // Deep zoom shows less than the minimum.
        let bounds = canvasBounds(fromOutput: rect)
        let width = min(1, max(Self.minimumOverlaySide, bounds.width))
        let height = min(1, max(Self.minimumOverlaySide, bounds.height))
        let box = EditCrop(
            x: min(max(0, bounds.x + (bounds.width - width) / 2), 1 - width),
            y: min(max(0, bounds.y + (bounds.height - height) / 2), 1 - height), width: width, height: height)
        let mark: EditMark =
            switch insertion {
            case .text:
                .text(
                    String(localized: "Text"), at: canvasPoint(CGPoint(x: rect.midX, y: rect.midY)), color: markColor,
                    size: markSize)
            case .redaction: .redaction(rect: box, style: redactionStyle)
            case .rectangle: .shape(.rectangle, rect: box, color: markColor, size: markSize)
            case .ellipse: .shape(.ellipse, rect: box, color: markColor, size: markSize)
            case .line: .line(from: from, to: to, arrowhead: false, color: markColor, size: markSize)
            case .arrow: .line(from: from, to: to, arrowhead: true, color: markColor, size: markSize)
            }
        markupTool = .select
        guard let id = addOverlay(mark) else { return }
        if insertion == .text { editingTextID = id }
    }

    /// One drawn stroke, one Undo step.
    @discardableResult
    func addStroke(viewPoints: [CGPoint], in size: CGSize, straight: Bool = false) -> UUID? {
        guard let ink = markupTool.ink, let style = inkStyles[ink], let first = viewPoints.first,
            let last = viewPoints.last, size.width > 0, size.height > 0
        else { return nil }
        let raw = straight ? [first, last] : viewPoints
        var simplified = inkPoints(raw, in: size)
        if simplified.count > strokeBudget {
            // Cut where the budget ran out.
            var fitting = 1
            var overflowing = raw.count
            while overflowing - fitting > 1 {
                let middle = (fitting + overflowing) / 2
                if inkPoints(Array(raw.prefix(middle)), in: size).count <= strokeBudget {
                    fitting = middle
                } else {
                    overflowing = middle
                }
            }
            simplified = inkPoints(Array(raw.prefix(fitting)), in: size)
        }
        guard !simplified.isEmpty, simplified.count <= strokeBudget else { return nil }
        let points = simplified.map {
            canvasPoint(
                CGPoint(x: min(max(0, $0.x / size.width), 1), y: min(max(0, $0.y / size.height), 1)))
        }
        return addOverlay(
            .stroke(EditStroke(ink: ink, color: style.color, size: style.size, opacity: style.opacity, points: points)),
            selecting: false)
    }

    /// Caps the stroke; a full edit warns.
    func canExtendInk(to viewPoints: [CGPoint], in size: CGSize) -> Bool {
        guard inkPoints(viewPoints, in: size).count > strokeBudget else { return true }
        if remainingStrokePoints <= EditStroke.maximumPoints { inkLimitBudget = remainingStrokePoints }
        return false
    }

    /// The committed stroke, in view points.
    private func inkPoints(_ viewPoints: [CGPoint], in size: CGSize) -> [CGPoint] {
        guard let ink = markupTool.ink, let style = inkStyles[ink] else { return [] }
        let drawn = ruler?.guide(viewPoints, in: size, inkWidth: style.viewWidth(for: ink, in: size)) ?? viewPoints
        guard !drawn.isEmpty else { return [] }
        // Zoomed out, one source pixel is smaller.
        let origin = outputPoint(EditPoint())
        let step = outputPoint(EditPoint(x: 1 / max(1, sourceSize.width), y: 0))
        let pixel = hypot((step.x - origin.x) * size.width, (step.y - origin.y) * size.height)
        let tolerance = min(Self.inkTolerance, pixel)
        // Douglas–Peucker: ink smooths what this drops.
        var kept = Set([0, drawn.count - 1])
        var spans = drawn.count > 2 ? [(0, drawn.count - 1)] : []
        while let (start, end) = spans.popLast() {
            var farthest = start
            var reach = 0.0
            for index in (start + 1)..<end {
                let distance = EditorMarkupOverlay.distance(from: drawn[index], to: drawn[start], drawn[end])
                if distance > reach { (farthest, reach) = (index, distance) }
            }
            guard reach > tolerance else { continue }
            kept.insert(farthest)
            spans += [(start, farthest), (farthest, end)]
        }
        return kept.sorted().map { drawn[$0] }
    }

    private var strokeBudget: Int { min(EditStroke.maximumPoints, remainingStrokePoints) }

    /// One engine limit for the whole edit.
    var remainingStrokePoints: Int {
        max(0, EditOverlay.maximumTotalStrokePoints - markupOverlays.strokePointCount)
    }

    /// Strokes shown when the drag starts.
    func erasableStrokes(in size: CGSize) -> [UUID: CGRect] {
        let visible = visibleOverlayIDs
        var bounds: [UUID: CGRect] = [:]
        for overlay in markupOverlays where visible.contains(overlay.id) {
            guard case .stroke(let stroke) = overlay.mark else { continue }
            let box = stroke.bounds
            // Corners suffice: canvas-to-view mapping is affine.
            let corners = [
                EditPoint(x: box.x, y: box.y), EditPoint(x: box.x + box.width, y: box.y),
                EditPoint(x: box.x, y: box.y + box.height), EditPoint(x: box.x + box.width, y: box.y + box.height),
            ].map { outputPoint($0) }
            let xs = corners.map { $0.x * size.width }
            let ys = corners.map { $0.y * size.height }
            let left = xs.min() ?? 0
            let top = ys.min() ?? 0
            let reach = stroke.ink.width(stroke.size, shortSide: min(size.width, size.height)) / 2
            bounds[overlay.id] = CGRect(x: left, y: top, width: (xs.max() ?? 0) - left, height: (ys.max() ?? 0) - top)
                .insetBy(dx: -reach, dy: -reach)
        }
        return bounds
    }

    /// Erases strokes only; other markup stays.
    func eraseStrokes(
        along path: [CGPoint], among candidates: [UUID: CGRect], in size: CGSize, radius: CGFloat,
        in interaction: EditorInteraction
    ) {
        guard let first = path.first else { return }
        let swept = path.dropFirst().reduce(CGRect(origin: first, size: .zero)) {
            $0.union(CGRect(origin: $1, size: .zero))
        }
        .insetBy(dx: -radius, dy: -radius)
        let sweeps = path.count == 1 ? [(first, first)] : Array(zip(path, path.dropFirst()))
        // Crossing segments touch between their ends.
        func gap(_ a: (CGPoint, CGPoint), _ b: (CGPoint, CGPoint)) -> CGFloat {
            func turn(_ p: CGPoint, _ q: CGPoint, _ r: CGPoint) -> CGFloat {
                (q.x - p.x) * (r.y - p.y) - (q.y - p.y) * (r.x - p.x)
            }
            if turn(a.0, a.1, b.0) * turn(a.0, a.1, b.1) < 0, turn(b.0, b.1, a.0) * turn(b.0, b.1, a.1) < 0 { return 0 }
            return min(
                EditorMarkupOverlay.distance(from: a.0, to: b.0, b.1),
                EditorMarkupOverlay.distance(from: a.1, to: b.0, b.1),
                EditorMarkupOverlay.distance(from: b.0, to: a.0, a.1),
                EditorMarkupOverlay.distance(from: b.1, to: a.0, a.1))
        }
        let shortSide = min(size.width, size.height)
        let erased = Set(
            markupOverlays.filter { overlay in
                guard let box = candidates[overlay.id], box.intersects(swept),
                    case .stroke(let stroke) = overlay.mark
                else { return false }
                let reach = radius + stroke.ink.width(stroke.size, shortSide: shortSide) / 2
                let points = stroke.points.map {
                    let output = outputPoint($0)
                    return CGPoint(x: output.x * size.width, y: output.y * size.height)
                }
                let segments = points.count == 1 ? [(points[0], points[0])] : Array(zip(points, points.dropFirst()))
                return segments.contains { start, stop in
                    CGRect(
                        x: min(start.x, stop.x), y: min(start.y, stop.y), width: abs(stop.x - start.x),
                        height: abs(stop.y - start.y)
                    ).insetBy(dx: -reach, dy: -reach).intersects(swept)
                        && sweeps.contains { gap($0, (start, stop)) <= reach }
                }
            }.map(\.id))
        guard !erased.isEmpty else { return }
        change(in: interaction) { values in
            values.overlays.removeAll { erased.contains($0.id) }
            values.photo.overlays.removeAll { erased.contains($0.id) }
            values.selectedOverlayIDs.subtract(erased)
        }
    }

    func toggleRuler() { ruler = ruler == nil ? EditorRuler() : nil }

    func rotateRuler(by degrees: Double) {
        guard let angle = ruler?.angle else { return }
        ruler?.angle = EditorRuler.normalized(angle + degrees)
    }

    func moveRuler(dx: Double, dy: Double) {
        guard let center = ruler?.center else { return }
        ruler?.center = CGPoint(x: min(max(0, center.x + dx), 1), y: min(max(0, center.y + dy), 1))
    }

    /// The selection's colour, else the active tool's.
    var activeColor: MarkColor {
        if let color = selectedOverlays.lazy.compactMap(\.mark.color).first { return color }
        if let ink = markupTool.ink, let style = inkStyles[ink] { return style.color }
        return markColor
    }

    var activeSize: MarkSize {
        if let size = selectedOverlays.lazy.compactMap(\.mark.size).first { return size }
        if let ink = markupTool.ink, let style = inkStyles[ink] { return style.size }
        return markSize
    }

    var activeOpacity: Double? {
        if !values.selectedOverlayIDs.isEmpty {
            return selectedOverlays.lazy.compactMap {
                if case .stroke(let stroke) = $0.mark { stroke.opacity } else { nil }
            }
            .first
        }
        return markupTool.ink.flatMap { inkStyles[$0]?.opacity }
    }

    /// Selected mask's style, else the default.
    var activeRedactionStyle: RedactionStyle {
        for overlay in selectedOverlays { if case .redaction(_, let style) = overlay.mark { return style } }
        return redactionStyle
    }

    /// Restyles selected masks in place.
    func setActiveRedactionStyle(_ style: RedactionStyle) {
        let masks = selectedOverlays.compactMap { overlay -> (UUID, EditMark)? in
            guard case .redaction(let rect, let current) = overlay.mark, current != style else { return nil }
            return (overlay.id, .redaction(rect: rect, style: style))
        }
        guard selectedOverlays.contains(where: { !$0.mark.isAnnotation }) else {
            redactionStyle = style
            return
        }
        updateOverlays(masks)
    }

    func setActiveColor(_ color: MarkColor) {
        let restyled = selectedOverlays.compactMap { overlay in overlay.mark.with(color: color).map { (overlay.id, $0) }
        }
        if !restyled.isEmpty {
            updateOverlays(restyled, in: markupStyleChange())
        } else if let ink = markupTool.ink {
            inkStyles[ink]?.color = color
        } else {
            markColor = color
        }
    }

    func setActiveSize(_ size: MarkSize) {
        let restyled = selectedOverlays.compactMap { overlay in overlay.mark.with(size: size).map { (overlay.id, $0) } }
        if !restyled.isEmpty {
            updateOverlays(restyled, in: markupStyleChange())
        } else if let ink = markupTool.ink {
            inkStyles[ink]?.size = size
        } else {
            markSize = size
        }
    }

    func setActiveOpacity(_ opacity: Double) {
        let clamped = min(max(opacity, EditStroke.opacityRange.lowerBound), EditStroke.opacityRange.upperBound)
        let restyled = selectedOverlays.compactMap { overlay -> (UUID, EditMark)? in
            guard case .stroke(var stroke) = overlay.mark else { return nil }
            stroke.opacity = clamped
            return (overlay.id, .stroke(stroke))
        }
        if !restyled.isEmpty {
            updateOverlays(restyled, in: markupStyleChange())
        } else if let ink = markupTool.ink {
            inkStyles[ink]?.opacity = clamped
        }
    }

    /// Coalesces a colour or slider drag.
    private func markupStyleChange() -> EditorInteraction {
        let token =
            if let current = markupStyleInteraction, isActiveInteraction(current) { current } else {
                beginInteraction()
            }
        markupStyleInteraction = token
        markupStyleEnd?.cancel()
        markupStyleEnd = Task {
            do { try await Task.sleep(for: Self.markupStyleSettle) } catch { return }
            endInteraction(token)
        }
        return token
    }

    @discardableResult
    func addOverlay(_ mark: EditMark, in interaction: EditorInteraction? = nil, selecting: Bool = true) -> UUID? {
        guard canAddOverlay, (try? mark.validate()) != nil else { return nil }
        if case .stroke(let stroke) = mark, stroke.points.count > remainingStrokePoints { return nil }
        let overlay = EditOverlay(mark: mark)
        let selection: Set<UUID> = selecting ? [overlay.id] : values.selectedOverlayIDs
        if isVideo {
            guard let timeline else { return nil }
            let sourceIndex = timeline.segment(at: position).sourceIndex
            guard values.sources.indices.contains(sourceIndex) else { return nil }
            let duration = values.sources[sourceIndex].duration
            change(in: interaction) {
                $0.overlays.append(TimedOverlay(overlay: overlay, sourceIndex: sourceIndex, start: 0, end: duration))
                $0.selectedOverlayIDs = selection
            }
        } else {
            change(in: interaction) {
                $0.photo.overlays.append(overlay)
                $0.selectedOverlayIDs = selection
            }
        }
        return overlay.id
    }

    func updateOverlay(_ id: UUID, _ mark: EditMark, in interaction: EditorInteraction? = nil) {
        updateOverlays([(id, mark)], in: interaction)
    }

    /// One Undo step for all.
    func updateOverlays(_ marks: [(UUID, EditMark)], in interaction: EditorInteraction? = nil) {
        guard !marks.isEmpty else { return }
        do {
            for (_, mark) in marks { try mark.validate() }
        } catch {
            report(error)
            return
        }
        change(in: interaction) { values in
            for (id, mark) in marks {
                if let index = values.overlays.firstIndex(where: { $0.id == id }) {
                    values.overlays[index].overlay.mark = mark
                }
                if let index = values.photo.overlays.firstIndex(where: { $0.id == id }) {
                    values.photo.overlays[index].mark = mark
                }
            }
        }
    }

    /// Viewer point, normalized; the other end stays.
    func moveEndpoint(
        _ id: UUID, of mark: EditMark, from: Bool, to point: CGPoint, snapping: Bool = false,
        in interaction: EditorInteraction
    ) {
        guard case .line(let start, let end, let arrowhead, let color, let size) = mark else { return }
        let moved = canvasPoint(snapping ? snappedToEighths(point, around: outputPoint(from ? end : start)) : point)
        let (head, tail) = from ? (moved, end) : (start, moved)
        guard EditOverlay.isLongEnough(from: head, to: tail) else { return }
        updateOverlay(
            id, .line(from: head, to: tail, arrowhead: arrowhead, color: color, size: size), in: interaction)
    }

    /// Shift: 45° steps in image pixels.
    private func snappedToEighths(_ point: CGPoint, around pivot: CGPoint) -> CGPoint {
        let pixels = outputSize
        guard pixels.width > 0, pixels.height > 0 else { return point }
        let dx = (point.x - pivot.x) * pixels.width
        let dy = (point.y - pivot.y) * pixels.height
        let step = Double.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        let length = hypot(dx, dy)
        return CGPoint(
            x: pivot.x + cos(angle) * length / pixels.width, y: pivot.y + sin(angle) * length / pixels.height)
    }

    func deleteOverlay(_ id: UUID) { deleteOverlays([id]) }

    /// Drawing tools never change masks.
    func toolReaches(_ overlay: EditOverlay) -> Bool {
        overlay.mark.isAnnotation || markupTool == .select || markupTool == .redact
    }

    func deleteOverlays(_ requested: Set<UUID>) {
        let ids = Set(markupOverlays.filter { requested.contains($0.id) && toolReaches($0) }.map(\.id))
        guard !ids.isEmpty else { return }
        markupLimitNotice = nil
        change { values in
            values.overlays.removeAll { ids.contains($0.id) }
            values.photo.overlays.removeAll { ids.contains($0.id) }
            values.selectedOverlayIDs.subtract(ids)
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
    func nudgeOverlay(_ id: UUID, dx: Double, dy: Double, in interaction: EditorInteraction? = nil) {
        guard let overlay = markupOverlays.first(where: { $0.id == id }), toolReaches(overlay) else { return }
        let origin = canvasPoint(CGPoint(x: 0.5, y: 0.5), clamped: false)
        let moved = canvasPoint(CGPoint(x: 0.5 + dx, y: 0.5 + dy), clamped: false)
        updateOverlay(id, overlay.mark.translated(dx: moved.x - origin.x, dy: moved.y - origin.y), in: interaction)
    }

    func scaleOverlay(_ id: UUID, by factor: Double) {
        guard let overlay = markupOverlays.first(where: { $0.id == id }), toolReaches(overlay) else { return }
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
        _ rect: EditCrop, horizontal: Int, vertical: Int, from origin: CGPoint, to destination: CGPoint,
        keepingAspect: Bool = false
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
        return resizedMarkupRect(rect, horizontal: xEdge, vertical: yEdge, to: point, keepingAspect: keepingAspect)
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

func resizedMarkupRect(
    _ rect: EditCrop, horizontal: Int, vertical: Int, to point: EditPoint, keepingAspect: Bool = false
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
    let free = EditCrop(x: left, y: top, width: min(1, right) - left, height: min(1, bottom) - top)
    guard keepingAspect, rect.width > 0, rect.height > 0 else { return free }
    // Shift scales uniformly from fixed edges.
    let grown =
        horizontal == 0
        ? free.height / rect.height
        : vertical == 0 ? free.width / rect.width : max(free.width / rect.width, free.height / rect.height)
    func room(_ edge: Int, _ start: Double, _ length: Double) -> Double {
        edge < 0 ? start + length : edge > 0 ? 1 - start : 2 * min(start + length / 2, 1 - start - length / 2)
    }
    let scale = min(
        max(grown, minimum / min(rect.width, rect.height)),
        room(horizontal, rect.x, rect.width) / rect.width, room(vertical, rect.y, rect.height) / rect.height)
    let width = rect.width * scale
    let height = rect.height * scale
    func origin(_ edge: Int, _ start: Double, _ length: Double, _ scaled: Double) -> Double {
        edge < 0 ? start + length - scaled : edge > 0 ? start : start + (length - scaled) / 2
    }
    return EditCrop(
        x: origin(horizontal, rect.x, rect.width, width), y: origin(vertical, rect.y, rect.height, height),
        width: width, height: height)
}

extension MarkColor {
    var title: String {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1).accessibilityName
    }
}

extension MarkSize {
    var title: String {
        switch self {
        case .extraSmall: String(localized: "Extra Small")
        case .small: String(localized: "Small")
        case .medium: String(localized: "Medium")
        case .large: String(localized: "Large")
        case .extraLarge: String(localized: "Extra Large")
        }
    }
}
