import AppKit
import Engine
import SwiftUI

/// Edits markup directly on the preview.
struct EditorMarkupOverlay: View {
    @Bindable var model: MediaEditorModel
    @State private var drag: MarkupDrag?
    @State private var hover: CGPoint?
    /// Drawn until the engine render includes it.
    @State private var settlingInk: LiveInk?
    private static let createThreshold = 3.0
    private static let handleRadius = 4.5
    private static let handleHitRadius = 10.0
    private static let lineHitDistance = 8.0
    private static let textScaleStep = 1.3
    private static let textFieldMinimumWidth = 120.0
    private static let textFieldPadding = 40.0
    private static let dash: [CGFloat] = [4, 3]
    static let space = "markup"
    private static let inkSpacing = 0.75
    private static let minimumRingDiameter = 6.0
    static let eraserRadius = 12.0

    struct LiveInk {
        var points: [CGPoint]
        let ink: EditStroke.Ink
        let style: InkStyle
        var revision = Int.max
        /// The budget ran out; drawing stops here.
        var capped = false
    }

    struct Handle: Equatable {
        let x: Int
        let y: Int
        static let all = [-1, 0, 1].flatMap { x in [-1, 0, 1].map { Handle(x: x, y: $0) } }.filter {
            $0.x != 0 || $0.y != 0
        }
        static let corners = all.filter { $0.x != 0 && $0.y != 0 }
    }

    enum Target {
        case handle(UUID, EditCrop, Handle, CGPoint)
        case textHandle(UUID, EditMark, center: CGPoint)
        case endpoint(UUID, EditMark, from: Bool)
        case body(UUID, EditMark)
        case empty
    }

    /// The selection moves as one.
    struct Move {
        var ids: [UUID]
        var marks: [EditMark]
        let origin: EditPoint
        let start: CGPoint
        let clicked: UUID
        let wasSelected: Bool
        /// Option-drag copies once it travels.
        var copying: Bool
    }

    enum MarkupDrag {
        case pending(CGPoint)
        case creating(UUID, CGPoint, EditorInteraction)
        case moving(Move, EditorInteraction)
        case resizing(UUID, EditCrop, Handle, CGPoint, EditorInteraction)
        case scalingText(UUID, EditMark, center: CGPoint, start: Double, EditorInteraction)
        case endpoint(UUID, EditMark, from: Bool, EditorInteraction)
        /// `under`: click target until the pointer travels.
        case inking(LiveInk, under: UUID?, start: CGPoint, EditorInteraction)
        case erasing(last: CGPoint, among: [UUID: CGRect], EditorInteraction)
        case ignored

        var interaction: EditorInteraction? {
            switch self {
            case .creating(_, _, let token), .moving(_, let token), .resizing(_, _, _, _, let token),
                .scalingText(_, _, _, _, let token), .endpoint(_, _, _, let token), .erasing(_, _, let token),
                .inking(_, _, _, let token):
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
                    .contextMenu { contextMenu }
                    .accessibilityHidden(true)
                Canvas { context, _ in
                    for overlay in candidates {
                        draw(overlay, hidden: !visible.contains(overlay.id), in: &context, size: size)
                    }
                    for live in liveInks { draw(live, in: &context, size: size) }
                    drawBrushRing(in: &context, size: size)
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
                EditorRulerView(model: model, size: size).clipped().transition(.opacity)
                ForEach(candidates, id: \.id) { overlay in
                    accessibilityElement(overlay, size: size)
                }
                textEditor(candidates, size: size)
            }
            .coordinateSpace(.named(Self.space))
            .animation(.easeInOut(duration: 0.15), value: model.ruler == nil)
        }
        .onChange(of: model.renderedRevision) { _, rendered in
            if let settlingInk, rendered >= settlingInk.revision { self.settlingInk = nil }
        }
        .onDisappear {
            if let token = drag?.interaction { model.endInteraction(token) }
            drag = nil
        }
    }

    private var liveInks: [LiveInk] {
        var inks = settlingInk.map { [$0] } ?? []
        if case .inking(let live, _, _, let token) = drag, model.isActiveInteraction(token) { inks.append(live) }
        return inks
    }

    /// Vector stand-in for the stroke being drawn.
    private func draw(_ live: LiveInk, in context: inout GraphicsContext, size: CGSize) {
        let width = live.style.viewWidth(for: live.ink, in: size)
        let points = model.ruler?.guide(live.points, in: size, inkWidth: width) ?? live.points
        guard let first = points.first else { return }
        var path = Path()
        path.move(to: first)
        path.addLines(points)
        let color = Color(cgColor: live.style.color.cgColor).opacity(live.style.opacity)
        context.stroke(
            path, with: .color(color),
            style: StrokeStyle(
                lineWidth: max(1, width),
                lineCap: live.ink == .marker ? .square : .round,
                lineJoin: .round))
    }

    /// Previews the brush's size and colour.
    private func drawBrushRing(in context: inout GraphicsContext, size: CGSize) {
        let erasing = if case .erasing = drag { true } else { false }
        guard drag == nil || erasing, let hover else { return }
        let diameter: CGFloat
        let color: Color
        if model.markupTool == .eraser {
            diameter = Self.eraserRadius * 2
            color = .white
        } else if let ink = model.markupTool.ink, let style = model.inkStyles[ink] {
            diameter = max(Self.minimumRingDiameter, style.viewWidth(for: ink, in: size))
            color = Color(cgColor: style.color.cgColor)
        } else {
            return
        }
        let ring = Path(
            ellipseIn: CGRect(x: hover.x - diameter / 2, y: hover.y - diameter / 2, width: diameter, height: diameter))
        context.stroke(ring, with: .color(.black.opacity(0.5)), lineWidth: 2.5)
        context.stroke(ring, with: .color(color), lineWidth: 1.5)
    }

    private var shownOverlays: [EditOverlay] {
        let visible = model.visibleOverlayIDs
        let selected = model.values.selectedOverlayIDs
        return model.markupOverlays.filter { visible.contains($0.id) || selected.contains($0.id) }
    }

    @ViewBuilder private var contextMenu: some View {
        if model.canEditMarkupItems {
            Button("Cut") { model.cutMarkup() }.disabled(!model.canCopyMarkup)
            Button("Copy") { model.copyMarkup() }.disabled(!model.canCopyMarkup)
            Button("Paste") { model.pasteMarkup() }.disabled(!model.canPasteMarkup())
            Button("Duplicate") { model.duplicateMarkup() }.disabled(!model.canCopyMarkup)
            if model.canCopyMarkup {
                Divider()
                ForEach(MarkupArrangement.allCases, id: \.self) { arrangement in
                    Button(arrangement.title) { model.arrange(arrangement) }.disabled(!model.canArrange(arrangement))
                }
            }
        }
        if let selected = model.selectedOverlay {
            Divider()
            if case .text = selected.mark {
                Button("Edit Text") { model.editingTextID = selected.id }
            }
            if case .redaction(_, let style) = selected.mark {
                Picker(
                    "Redaction style",
                    selection: Binding(get: { style }, set: { model.setActiveRedactionStyle($0) })
                ) {
                    ForEach(RedactionStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            if let current = selected.mark.size {
                Picker("Thickness", selection: Binding(get: { current }, set: { model.setActiveSize($0) })) {
                    ForEach(MarkSize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
        }
        if model.canCopyMarkup {
            Divider()
            Button("Delete", role: .destructive) { model.deleteOverlays(model.values.selectedOverlayIDs) }
        }
    }

    @ViewBuilder private func textEditor(_ candidates: [EditOverlay], size: CGSize) -> some View {
        if let id = model.editingTextID, let overlay = candidates.first(where: { $0.id == id }),
            case .text(let text, let at, _, let markSize) = overlay.mark
        {
            let frame = textFrame(text, at: at, size: markSize, size)
            MarkupTextField(model: model, id: id, text: text, fontSize: textFontSize(markSize, size))
                .frame(width: max(Self.textFieldMinimumWidth, frame.width + Self.textFieldPadding))
                .position(x: frame.midX, y: frame.midY)
        }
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

    /// Engine size with its floor, in points.
    private func textFontSize(_ markSize: MarkSize, _ size: CGSize) -> CGFloat {
        let pixels = max(1, min(model.outputSize.width, model.outputSize.height))
        return EditOverlay.fontSize(for: markSize, shortSide: pixels) * min(size.width, size.height) / pixels
    }

    private func textFrame(_ text: String, at point: EditPoint, size markSize: MarkSize, _ size: CGSize) -> CGRect {
        let font = NSFont.systemFont(ofSize: textFontSize(markSize, size), weight: .heavy)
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
        case .text(let text, let at, _, let markSize):
            guard handle.x != 0, handle.y != 0 else { return nil }
            let frame = textFrame(text, at: at, size: markSize, size)
            return CGPoint(x: handle.x < 0 ? frame.minX : frame.maxX, y: handle.y < 0 ? frame.minY : frame.maxY)
        case .line: return nil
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
        let selected = model.values.selectedOverlayIDs.contains(overlay.id)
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
        // Hollow rings: a group's ends aren't handles.
        if selected, model.values.selectedOverlayIDs.count > 1, case .line(let from, let to, _, _, _) = overlay.mark {
            for point in [viewPoint(from, size), viewPoint(to, size)] {
                let ring = Path(
                    ellipseIn: CGRect(
                        x: point.x - Self.handleRadius, y: point.y - Self.handleRadius, width: Self.handleRadius * 2,
                        height: Self.handleRadius * 2))
                context.stroke(ring, with: .color(.black.opacity(0.55)), lineWidth: 3)
                context.stroke(ring, with: .color(.white), lineWidth: 1.5)
            }
        }
        guard model.values.selectedOverlayID == overlay.id, model.editingTextID != overlay.id else { return }
        let points: [CGPoint]
        switch overlay.mark {
        case .redaction, .shape, .stroke, .text:
            points = Handle.all.compactMap { handleLocation($0, overlay.mark, size) }
        case .line(let from, let to, _, _, _): points = [viewPoint(from, size), viewPoint(to, size)]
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
                Self.lineHitDistance, stroke.ink.width(stroke.size, shortSide: min(size.width, size.height)) / 2)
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
                for position in Handle.all {
                    guard let location = handleLocation(position, selected.mark, size) else { continue }
                    if hypot(location.x - point.x, location.y - point.y) <= Self.handleHitRadius {
                        return .handle(selected.id, rect, position, location)
                    }
                }
            case .line(let from, let to, _, _, _):
                for (isFrom, end) in [(false, to), (true, from)] {
                    let location = viewPoint(end, size)
                    if hypot(location.x - point.x, location.y - point.y) <= Self.handleHitRadius {
                        return .endpoint(selected.id, selected.mark, from: isFrom)
                    }
                }
            case .text(_, let at, _, _):
                for corner in Handle.corners {
                    guard let location = handleLocation(corner, selected.mark, size) else { continue }
                    if hypot(location.x - point.x, location.y - point.y) <= Self.handleHitRadius {
                        return .textHandle(selected.id, selected.mark, center: viewPoint(at, size))
                    }
                }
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
        case .textHandle(let id, let mark, let center):
            guard model.values.selectedOverlayID == id,
                let corner = Handle.corners.compactMap({ handleLocation($0, mark, size) }).min(by: {
                    hypot($0.x - hover.x, $0.y - hover.y) < hypot($1.x - hover.x, $1.y - hover.y)
                })
            else { return .default }
            return .frameResize(position: Self.resizePosition(corner, around: center))
        case .endpoint: return .rectSelection
        case .body: return .grabIdle
        case .empty:
            switch model.markupTool {
            case .select: return .default
            case .pen, .marker, .pencil, .eraser, .redact: return .rectSelection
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
                var current = drag ?? begin(at: value.startLocation, size: size)
                update(&current, to: value.location, size: size)
                drag = current
            }
            .onEnded { value in
                if let settled = finish(drag, at: value.location, size: size) { settlingInk = settled }
                drag = nil
            }
    }

    /// Modifiers come from the event in use.
    func begin(
        at point: CGPoint, size: CGSize, modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags
    ) -> MarkupDrag {
        if model.editingTextID != nil { model.editingTextID = nil }
        // Ink drags never move items; clicks select.
        if let ink = model.markupTool.ink, let style = model.inkStyles[ink] {
            let under: UUID? =
                if case .body(let id, _) = target(at: point, size: size) { id } else { nil }
            let spent = model.remainingStrokePoints == 0
            return .inking(
                LiveInk(points: spent ? [] : [clamped(point, size)], ink: ink, style: style, capped: spent),
                under: under, start: point, model.beginPointerDrag())
        }
        if model.markupTool == .eraser {
            let token = model.beginPointerDrag()
            let candidates = model.erasableStrokes(in: size)
            model.eraseStrokes(along: [point], among: candidates, in: size, radius: Self.eraserRadius, in: token)
            return .erasing(last: point, among: candidates, token)
        }
        switch target(at: point, size: size) {
        case .handle(let id, let rect, let handle, let location):
            let token = model.beginPointerDrag()
            return .resizing(id, rect, handle, normalized(location, size), token)
        case .textHandle(let id, let mark, let center):
            let token = model.beginPointerDrag()
            return .scalingText(
                id, mark, center: center, start: max(1, hypot(point.x - center.x, point.y - center.y)), token)
        case .endpoint(let id, let mark, let from):
            let token = model.beginPointerDrag()
            return .endpoint(id, mark, from: from, token)
        case .body(let id, _):
            let wasSelected = model.values.selectedOverlayIDs.contains(id)
            let extending = !modifiers.isDisjoint(with: [.shift, .command])
            if extending {
                model.toggleOverlaySelection(id)
                guard !wasSelected else { return .ignored }
            } else if !wasSelected {
                model.selectOverlay(id)
            }
            let moved = model.selectedOverlays
            let token = model.beginPointerDrag()
            return .moving(
                Move(
                    ids: moved.map(\.id), marks: moved.map(\.mark),
                    origin: model.canvasPoint(normalized(point, size), clamped: false), start: point, clicked: id,
                    wasSelected: wasSelected && moved.count == 1, copying: modifiers.contains(.option)),
                token)
        case .empty:
            switch model.markupTool {
            case .select:
                model.selectOverlay(nil)
                return .ignored
            case .redact: return .pending(point)
            case .pen, .marker, .pencil, .eraser: return .ignored
            }
        }
    }

    private func clamped(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: min(max(0, point.x), size.width), y: min(max(0, point.y), size.height))
    }

    private func outputRect(from start: CGPoint, to end: CGPoint, size: CGSize) -> CGRect {
        let a = normalized(start, size)
        let b = normalized(end, size)
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
    }

    /// Shift makes a square in image pixels.
    private func creationRect(from start: CGPoint, to point: CGPoint, size: CGSize, square: Bool) -> CGRect {
        guard square, model.outputSize.width > 0, model.outputSize.height > 0 else {
            return outputRect(from: start, to: point, size: size)
        }
        let pixels = model.outputSize
        let dx = (point.x - start.x) / max(1, size.width) * pixels.width
        let dy = (point.y - start.y) / max(1, size.height) * pixels.height
        let side = max(abs(dx), abs(dy))
        let corner = CGPoint(
            x: start.x + (dx < 0 ? -side : side) / pixels.width * size.width,
            y: start.y + (dy < 0 ? -side : side) / pixels.height * size.height)
        return outputRect(from: start, to: corner, size: size)
    }

    func update(
        _ drag: inout MarkupDrag, to point: CGPoint, size: CGSize,
        modifiers: NSEvent.ModifierFlags = NSEvent.modifierFlags
    ) {
        let constrained = modifiers.contains(.shift)
        switch drag {
        case .pending(let start):
            guard hypot(point.x - start.x, point.y - start.y) >= Self.createThreshold,
                let mark = model.newRedaction(
                    outputRect: creationRect(from: start, to: point, size: size, square: constrained))
            else { return }
            let token = model.beginPointerDrag()
            if let id = model.addOverlay(mark, in: token) {
                drag = .creating(id, start, token)
            } else {
                model.endInteraction(token)
                drag = .ignored
            }
        case .creating(let id, let start, let token):
            if let mark = model.newRedaction(
                outputRect: creationRect(from: start, to: point, size: size, square: constrained))
            {
                model.updateOverlay(id, mark, in: token)
            }
        case .moving(var move, let token):
            if move.copying {
                guard hypot(point.x - move.start.x, point.y - move.start.y) >= Self.createThreshold else { return }
                move.copying = false
                move.ids = model.duplicateInPlace(move.ids, in: token)
                guard !move.ids.isEmpty else {
                    model.endInteraction(token)
                    drag = .ignored
                    return
                }
                drag = .moving(move, token)
            }
            let current = model.canvasPoint(normalized(point, size), clamped: false)
            let marks = move.marks.translated(dx: current.x - move.origin.x, dy: current.y - move.origin.y)
            model.updateOverlays(Array(zip(move.ids, marks)), in: token)
        case .resizing(let id, let rect, let handle, let origin, let token):
            guard let overlay = model.markupOverlays.first(where: { $0.id == id }) else { return }
            switch overlay.mark {
            case .redaction(_, let style):
                let resized = resizedMarkupRect(
                    rect, horizontal: handle.x, vertical: handle.y, to: model.canvasPoint(normalized(point, size)),
                    keepingAspect: constrained)
                model.updateOverlay(id, .redaction(rect: resized, style: style), in: token)
            case .shape(let shape, _, let color, let markSize):
                let resized = model.resizeBox(
                    rect, horizontal: handle.x, vertical: handle.y, from: origin, to: normalized(point, size),
                    keepingAspect: constrained)
                model.updateOverlay(id, .shape(shape, rect: resized, color: color, size: markSize), in: token)
            case .stroke(let stroke):
                let resized = model.resizeBox(
                    rect, horizontal: handle.x, vertical: handle.y, from: origin, to: normalized(point, size),
                    keepingAspect: constrained)
                model.updateOverlay(id, .stroke(stroke.fitted(to: resized)), in: token)
            case .line, .text: break
            }
        case .scalingText(let id, let mark, let center, let start, let token):
            guard let markSize = mark.size, let index = MarkSize.allCases.firstIndex(of: markSize) else { return }
            let ratio = max(0.01, hypot(point.x - center.x, point.y - center.y)) / start
            let steps = Int((log(ratio) / log(Self.textScaleStep)).rounded())
            let next = MarkSize.allCases[min(max(0, index + steps), MarkSize.allCases.count - 1)]
            if let resized = mark.with(size: next) { model.updateOverlay(id, resized, in: token) }
        case .endpoint(let id, let mark, let from, let token):
            model.moveEndpoint(
                id, of: mark, from: from, to: normalized(point, size), snapping: constrained, in: token)
        case .inking(var live, var under, let start, let token):
            if hypot(point.x - start.x, point.y - start.y) >= Self.createThreshold { under = nil }
            defer { drag = .inking(live, under: under, start: start, token) }
            let current = clamped(point, size)
            guard model.isActiveInteraction(token), !live.capped, let first = live.points.first,
                let last = live.points.last
            else { return }
            let points: [CGPoint]
            if constrained {
                points = [first, current]
            } else if hypot(current.x - last.x, current.y - last.y) >= Self.inkSpacing {
                points = model.ruler?.appending(current, to: live.points, in: size) ?? live.points + [current]
            } else {
                return
            }
            if model.canExtendInk(to: points, in: size) { live.points = points } else { live.capped = true }
        case .erasing(let last, let candidates, let token):
            hover = point
            model.eraseStrokes(along: [last, point], among: candidates, in: size, radius: Self.eraserRadius, in: token)
            drag = .erasing(last: point, among: candidates, token)
        case .ignored: break
        }
    }

    /// Returns ink to draw until rendered.
    func finish(_ drag: MarkupDrag?, at point: CGPoint, size: CGSize) -> LiveInk? {
        switch drag {
        case .inking(var live, let under, _, let token):
            guard model.isActiveInteraction(token) else { break }
            model.endInteraction(token)
            if let under {
                model.selectOverlay(under)
            } else if model.addStroke(viewPoints: live.points, in: size) != nil {
                live.revision = model.revision
                return live
            }
        case .pending:
            model.selectOverlay(nil)
        case .moving(let move, let token):
            model.endInteraction(token)
            // Clicking selected text again edits it.
            if move.wasSelected, case .text = move.marks.first,
                hypot(point.x - move.start.x, point.y - move.start.y) < Self.createThreshold
            {
                model.editingTextID = move.clicked
            }
        case .creating(_, _, let token), .resizing(_, _, _, _, let token), .scalingText(_, _, _, _, let token),
            .endpoint(_, _, _, let token), .erasing(_, _, let token):
            model.endInteraction(token)
        case .ignored, .none: break
        }
        return nil
    }

    private func accessibilityElement(_ overlay: EditOverlay, size: CGSize) -> some View {
        let frame = outline(overlay.mark, size).boundingRect.insetBy(dx: -4, dy: -4)
        let id = overlay.id
        let step = MediaEditorModel.overlayNudge
        let isText = if case .text = overlay.mark { true } else { false }
        return Color.clear
            .frame(width: max(1, frame.width), height: max(1, frame.height))
            .position(x: frame.midX, y: frame.midY)
            .allowsHitTesting(false)
            .accessibilityElement()
            .accessibilityLabel(Text(model.overlayName(overlay)))
            .accessibilityValue(Text(model.overlayDescription(overlay)))
            .accessibilityAddTraits(model.values.selectedOverlayIDs.contains(id) ? [.isSelected] : [])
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
            .accessibilityActions {
                if isText {
                    Button("Edit Text") {
                        model.selectOverlay(id)
                        model.editingTextID = id
                    }
                }
            }
            .accessibilityAction(named: Text("Delete")) { model.deleteOverlay(id) }
    }
}

/// Edits text in place over the preview.
struct MarkupTextField: View {
    @Bindable var model: MediaEditorModel
    let id: UUID
    let text: String
    var fontSize = NSFont.systemFontSize
    @State private var draft = ""
    @State private var interaction: EditorInteraction?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 4) {
            TextField(
                "Text",
                text: Binding(
                    get: { draft },
                    set: { entered in
                        draft = entered.replacing(/\R/, with: " ")
                        guard let selected = model.selectedOverlay, selected.id == id,
                            case .text(_, let at, let color, let size) = selected.mark
                        else { return }
                        let mark = EditMark.text(draft, at: at, color: color, size: size)
                        if (try? mark.validate()) != nil {
                            model.invalidFields.remove(MediaEditorModel.overlayTextField)
                            model.updateOverlay(id, mark, in: ensureInteraction())
                        } else {
                            model.invalidFields.insert(MediaEditorModel.overlayTextField)
                        }
                    })
            )
            .textFieldStyle(.plain)
            .font(.system(size: fontSize, weight: .heavy))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            .focused($focused)
            .onSubmit { focused = false }
            .onExitCommand { focused = false }
            if model.invalidFields.contains(MediaEditorModel.overlayTextField),
                !draft.trimmingCharacters(in: .whitespaces).isEmpty
            {
                ProblemLabel(
                    text: String(localized: "Enter 1 to \(EditOverlay.maximumTextLength) characters on one line.")
                )
                .font(.caption)
                .padding(4)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 6))
            }
        }
        .onAppear {
            draft = text
            // SwiftUI drops focus requested before installation.
            Task { focused = true }
        }
        .onChange(of: text) { _, text in if !focused { draft = text } }
        .onChange(of: focused) { _, focused in
            if focused {
                _ = ensureInteraction()
            } else {
                commit()
            }
        }
        .onDisappear(perform: commit)
    }

    /// Empty text removes the item.
    private func commit() {
        model.invalidFields.remove(MediaEditorModel.overlayTextField)
        finishInteraction()
        if draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            model.markupOverlays.contains(where: { $0.id == id })
        {
            model.deleteOverlay(id)
        }
        draft = text
        if model.editingTextID == id { model.editingTextID = nil }
    }

    private func ensureInteraction() -> EditorInteraction {
        if let interaction, model.isActiveInteraction(interaction) { return interaction }
        let token = model.beginInteraction()
        interaction = token
        return token
    }

    private func finishInteraction() {
        guard let token = interaction else { return }
        interaction = nil
        model.endInteraction(token)
    }
}
