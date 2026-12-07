import AppKit
import SwiftUI

/// Drawing guide; never an edit.
struct EditorRuler: Equatable {
    static let width = 56.0
    static let edgeReach = 20.0
    static let snapStep = 45.0
    static let snapTolerance = 2.0
    static let keyStep = 1.0
    static let largeKeyStep = 15.0
    static let nudge = 0.01

    /// Normalized to the image frame, top-left.
    var center = CGPoint(x: 0.5, y: 0.5)
    /// Degrees, counter-clockwise on screen.
    var angle = 0.0

    static func normalized(_ angle: Double) -> Double {
        let wrapped = angle.truncatingRemainder(dividingBy: 360)
        if wrapped > 180 { return wrapped - 360 }
        if wrapped <= -180 { return wrapped + 360 }
        return wrapped
    }

    /// Multiples of 45° attract within 2°.
    static func snapped(_ angle: Double) -> (angle: Double, snapped: Bool) {
        let nearest = (angle / snapStep).rounded() * snapStep
        return abs(angle - nearest) <= snapTolerance ? (normalized(nearest), true) : (normalized(angle), false)
    }

    func centerPoint(in size: CGSize) -> CGPoint { CGPoint(x: center.x * size.width, y: center.y * size.height) }

    var direction: CGVector {
        let radians = angle * .pi / 180
        return CGVector(dx: cos(radians), dy: -sin(radians))
    }

    /// Points toward the lower edge at 0°.
    var normal: CGVector { CGVector(dx: -direction.dy, dy: direction.dx) }

    /// Which edge a stroke follows, if any.
    private func edgeSide(of start: CGPoint, in size: CGSize) -> Double? {
        let origin = centerPoint(in: size)
        let offset = (start.x - origin.x) * normal.dx + (start.y - origin.y) * normal.dy
        let half = Self.width / 2
        guard abs(offset) > half, abs(offset) <= half + Self.edgeReach else { return nil }
        return offset < 0 ? -1 : 1
    }

    private func distanceAlong(_ point: CGPoint, in size: CGSize) -> Double {
        let origin = centerPoint(in: size)
        return (point.x - origin.x) * direction.dx + (point.y - origin.y) * direction.dy
    }

    /// Guided strokes need only their turning points.
    func appending(_ point: CGPoint, to points: [CGPoint], in size: CGSize) -> [CGPoint] {
        guard let start = points.first, points.count > 1, edgeSide(of: start, in: size) != nil else {
            return points + [point]
        }
        let before = distanceAlong(points[points.count - 2], in: size)
        let last = distanceAlong(points[points.count - 1], in: size)
        let turns = (last - before) * (distanceAlong(point, in: size) - last) < 0
        return (turns ? points : points.dropLast()) + [point]
    }

    /// Snaps strokes starting near an edge.
    func guide(_ points: [CGPoint], in size: CGSize, inkWidth: CGFloat) -> [CGPoint] {
        guard let start = points.first, let side = edgeSide(of: start, in: size) else { return points }
        let origin = centerPoint(in: size)
        let along = direction
        let across = normal
        let line = side * (Self.width / 2 + inkWidth / 2)
        let projected = points.map { point in
            let distance = distanceAlong(point, in: size)
            return CGPoint(
                x: origin.x + distance * along.dx + line * across.dx,
                y: origin.y + distance * along.dy + line * across.dy)
        }
        let image = CGRect(origin: .zero, size: size)
        guard projected.count > 1 else { return projected.filter { image.contains($0) } }
        // Clipping, not clamping, keeps the edge straight.
        var clipped: [CGPoint] = []
        segments: for (start, end) in zip(projected, projected.dropFirst()) {
            let dx = end.x - start.x
            let dy = end.y - start.y
            var entry = 0.0
            var exit = 1.0
            for (p, q) in [
                (-dx, start.x - image.minX), (dx, image.maxX - start.x), (-dy, start.y - image.minY),
                (dy, image.maxY - start.y),
            ] {
                if p == 0 {
                    if q < 0 { continue segments }
                } else if p < 0 {
                    entry = max(entry, q / p)
                } else {
                    exit = min(exit, q / p)
                }
            }
            guard entry <= exit else { continue }
            let first = CGPoint(x: start.x + dx * entry, y: start.y + dy * entry)
            if clipped.last != first { clipped.append(first) }
            clipped.append(CGPoint(x: start.x + dx * exit, y: start.y + dy * exit))
        }
        return clipped
    }

    var degreesText: String { formattedAngle(width: .narrow) }

    /// Spoken form, such as “30 degrees”.
    var spokenAngle: String { formattedAngle(width: .wide) }

    private func formattedAngle(width: Measurement<UnitAngle>.FormatStyle.UnitWidth) -> String {
        Measurement(value: angle.rounded(), unit: UnitAngle.degrees).formatted(.measurement(width: width))
    }
}

/// Drag moves; handles rotate.
struct EditorRulerView: View {
    @Bindable var model: MediaEditorModel
    let size: CGSize
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var moveOrigin: CGPoint?
    @State private var rotationOrigin: Double?
    private static let tickSpacing = 10.0
    private static let handleOffsetFraction = 0.32
    private static let handleSize = 28.0

    var body: some View {
        if let ruler = model.ruler {
            let center = ruler.centerPoint(in: size)
            let length = hypot(size.width, size.height) * 1.5
            let handleDistance = min(size.width, size.height) * Self.handleOffsetFraction
            ZStack {
                bar(ruler)
                    .frame(width: length, height: EditorRuler.width)
                    .rotationEffect(.degrees(-ruler.angle))
                    .position(center)
                    .gesture(moveGesture(ruler))
                ForEach([-1.0, 1.0], id: \.self) { side in
                    rotateHandle
                        .position(
                            x: center.x + ruler.direction.dx * handleDistance * side,
                            y: center.y + ruler.direction.dy * handleDistance * side
                        )
                        .gesture(rotateGesture(ruler, center: center))
                }
            }
            .gesture(
                RotateGesture()
                    .onChanged { value in
                        let start = rotationOrigin ?? ruler.angle
                        rotationOrigin = start
                        setAngle(start - value.rotation.degrees)
                    }
                    .onEnded { _ in rotationOrigin = nil }
            )
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text("Ruler"))
            .accessibilityValue(Text(ruler.spokenAngle))
            .accessibilityAdjustableAction { direction in
                switch direction {
                case .increment: model.rotateRuler(by: EditorRuler.largeKeyStep)
                case .decrement: model.rotateRuler(by: -EditorRuler.largeKeyStep)
                @unknown default: break
                }
            }
            .accessibilityAction(named: Text("Move Left")) { model.moveRuler(dx: -EditorRuler.nudge, dy: 0) }
            .accessibilityAction(named: Text("Move Right")) { model.moveRuler(dx: EditorRuler.nudge, dy: 0) }
            .accessibilityAction(named: Text("Move Up")) { model.moveRuler(dx: 0, dy: -EditorRuler.nudge) }
            .accessibilityAction(named: Text("Move Down")) { model.moveRuler(dx: 0, dy: EditorRuler.nudge) }
        }
    }

    private func bar(_ ruler: EditorRuler) -> some View {
        let strong = contrast == .increased
        return ZStack {
            Rectangle().fill(.white.opacity(reduceTransparency || strong ? 1 : 0.72))
            Canvas { context, canvas in
                let middle = canvas.width / 2
                let count = Int(middle / Self.tickSpacing)
                for index in -count...count {
                    let x = middle + Double(index) * Self.tickSpacing
                    let tall = index.isMultiple(of: 5)
                    let height = tall ? 14.0 : 8.0
                    for edge in [0.0, canvas.height - height] {
                        context.fill(
                            Path(CGRect(x: x - 0.5, y: edge, width: 1, height: height)),
                            with: .color(.black.opacity(strong ? 1 : 0.7)))
                    }
                }
            }
            Text(ruler.degreesText)
                .font(.callout.monospacedDigit().weight(strong ? .bold : .semibold))
                .foregroundStyle(.black)
            Rectangle().strokeBorder(.black.opacity(strong ? 0.9 : 0.35), lineWidth: strong ? 1.5 : 1)
        }
        .contentShape(Rectangle())
        .pointerStyle(.grabIdle)
    }

    private var rotateHandle: some View {
        Image(systemName: "arrow.trianglehead.2.clockwise.rotate.90")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.black)
            .frame(width: Self.handleSize, height: Self.handleSize)
            .background(.white, in: Circle())
            .overlay(Circle().strokeBorder(.black.opacity(contrast == .increased ? 0.9 : 0.35), lineWidth: 1))
            .contentShape(Circle())
            .help("Drag to rotate the ruler")
    }

    private func moveGesture(_ ruler: EditorRuler) -> some Gesture {
        DragGesture(coordinateSpace: .named(EditorMarkupOverlay.space))
            .onChanged { value in
                let origin = moveOrigin ?? ruler.center
                moveOrigin = origin
                model.ruler?.center = CGPoint(
                    x: min(max(0, origin.x + value.translation.width / max(1, size.width)), 1),
                    y: min(max(0, origin.y + value.translation.height / max(1, size.height)), 1))
            }
            .onEnded { _ in moveOrigin = nil }
    }

    private func rotateGesture(_ ruler: EditorRuler, center: CGPoint) -> some Gesture {
        DragGesture(coordinateSpace: .named(EditorMarkupOverlay.space))
            .onChanged { value in
                let pointer = atan2(-(value.location.y - center.y), value.location.x - center.x) * 180 / .pi
                let start = atan2(-(value.startLocation.y - center.y), value.startLocation.x - center.x) * 180 / .pi
                let origin = rotationOrigin ?? ruler.angle
                rotationOrigin = origin
                setAngle(origin + pointer - start)
            }
            .onEnded { _ in rotationOrigin = nil }
    }

    private func setAngle(_ angle: Double) {
        let result = EditorRuler.snapped(angle)
        let wasSnapped = model.ruler.map { EditorRuler.snapped($0.angle).snapped && $0.angle == result.angle } ?? false
        model.ruler?.angle = result.angle
        if result.snapped, !wasSnapped {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
    }
}
