import AppKit
import MenuCatalog
import SwiftUI

@MainActor
@Observable
final class FinderRadialMenu {
    private let panel = NSPanel(
        contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    private var origin = CGPoint.zero
    private var center = CGPoint.zero
    private var visibleFrame = CGRect.zero
    private var scale: CGFloat = 1
    private(set) var armed = false
    private(set) var nodes = [MenuNode?]()
    private(set) var highlighted: Int?
    var isOpen: Bool { !nodes.isEmpty }
    var selection: MenuNode? { highlighted.flatMap { nodes[$0] } }

    init() {
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.transient, .fullScreenAuxiliary]
        panel.animationBehavior = .none
    }

    func begin(at point: CGPoint, start: TimeInterval, duration: TimeInterval) {
        guard let primary = NSScreen.screens.first else { return }
        origin = FinderContextClickMonitor.screenPoint(point, primary: primary.frame)
        let screen = NSScreen.screens.first { $0.frame.contains(origin) } ?? primary
        visibleFrame = screen.visibleFrame
        let frame = Self.frame(center: CGPoint(x: origin.x, y: origin.y - 20), radius: 16, in: visibleFrame)
        panel.setFrame(frame, display: false)
        panel.contentView = NSHostingView(rootView: HoldGauge(start: start, duration: duration))
        panel.orderFrontRegardless()
    }

    func open(_ choices: [MenuNode?], size: FinderGestureSettings.Size) {
        guard !visibleFrame.isEmpty else { return }
        scale = min(size.scale, visibleFrame.width / 396, visibleFrame.height / 396)
        nodes = choices
        let frame = Self.frame(center: origin, radius: 198 * scale, in: visibleFrame)
        center = CGPoint(x: frame.midX, y: frame.midY)
        panel.contentView = nil
        panel.setFrame(frame, display: false)
        armed = hypot(origin.x - center.x, origin.y - center.y) < 58 * scale
        panel.contentView = NSHostingView(rootView: LiveRadialChoices(menu: self, scale: scale))
        panel.orderFrontRegardless()
    }

    static func frame(center: CGPoint, radius: CGFloat, in bounds: CGRect) -> CGRect {
        let diameter = 2 * radius
        return CGRect(
            x: min(max(center.x - radius, bounds.minX), bounds.maxX - diameter),
            y: min(max(center.y - radius, bounds.minY), bounds.maxY - diameter),
            width: diameter, height: diameter)
    }

    func move(to point: CGPoint) {
        guard let primary = NSScreen.screens.first else { return }
        let location = FinderContextClickMonitor.screenPoint(point, primary: primary.frame)
        let x = (location.x - center.x) / scale
        let y = (center.y - location.y) / scale
        if hypot(x, y) < 58 { armed = true }
        highlighted = Self.highlight(
            x: x, y: y, travel: hypot(location.x - origin.x, location.y - origin.y) / scale,
            armed: armed, nodes: nodes)
    }

    static func highlight(x: CGFloat, y: CGFloat, travel: CGFloat, armed: Bool, nodes: [MenuNode?]) -> Int? {
        guard armed, travel >= 58, let index = segment(x: x, y: y, count: nodes.count), nodes[index] != nil
        else { return nil }
        return index
    }

    static func segment(x: CGFloat, y: CGFloat, count: Int) -> Int? {
        guard count > 0, (58...190).contains(hypot(x, y)) else { return nil }
        let span = 2 * CGFloat.pi / CGFloat(count)
        let angle = atan2(x, -y)
        let index = (angle / span).rounded()
        guard abs(angle - index * span) < span / 2 - 0.018 else { return nil }
        return (Int(index) + count) % count
    }

    func close() {
        panel.orderOut(nil)
        panel.contentView = nil
    }
}

private struct HoldGauge: View {
    let start: TimeInterval
    let duration: TimeInterval

    var body: some View {
        TimelineView(.animation) { _ in
            let progress = (ProcessInfo.processInfo.systemUptime - start) / duration
            ZStack {
                Circle().fill(Color(nsColor: .windowBackgroundColor))
                Circle().stroke(.secondary.opacity(0.3), lineWidth: 3).padding(4)
                Circle().trim(from: 0, to: min(1, max(0, progress)))
                    .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(4)
            }
        }
        .frame(width: 32, height: 32)
    }
}

private struct LiveRadialChoices: View {
    let menu: FinderRadialMenu
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        RadialChoices(nodes: menu.nodes, highlighted: menu.highlighted, armed: menu.armed)
            .scaleEffect(scale * (expanded || reduceMotion ? 1 : 0.4))
            .frame(width: 396 * scale, height: 396 * scale)
            .onAppear { withAnimation(.easeOut(duration: 0.13)) { expanded = true } }
    }
}

struct RadialChoices: View {
    let nodes: [MenuNode?]
    let highlighted: Int?
    var armed = true

    var body: some View {
        let span = 2 * Double.pi / Double(max(1, nodes.count))
        ZStack {
            ForEach(nodes.indices, id: \.self) { index in
                let node = nodes[index]
                let angle = Double(index) * span - .pi / 2
                let active = highlighted == index
                let sector = Sector(angle: angle, span: span)
                sector.fill(Color(nsColor: active ? .selectedContentBackgroundColor : .windowBackgroundColor))
                    .overlay(sector.strokeBorderColor(active: active))
                VStack(spacing: 4) {
                    Text(verbatim: node?.label ?? "–")
                        .font(.system(size: 14, weight: .medium))
                        .multilineTextAlignment(.center)
                        .lineLimit(3)
                        .minimumScaleFactor(0.85)
                    if case .submenu? = node {
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
                    }
                }
                .foregroundStyle(Color(nsColor: active ? .selectedMenuItemTextColor : .labelColor))
                .frame(width: 106, height: 78)
                .offset(x: cos(angle) * 123, y: sin(angle) * 123)
            }
            Circle().fill(Color(nsColor: .windowBackgroundColor))
                .frame(width: 98, height: 98)
                .overlay {
                    if !armed {
                        Text("Start here").multilineTextAlignment(.center).frame(width: 82)
                    } else if let highlighted, nodes.indices.contains(highlighted), let selection = nodes[highlighted] {
                        Text(verbatim: selection.label).font(.headline).multilineTextAlignment(.center)
                            .lineLimit(3).minimumScaleFactor(0.85).frame(width: 82)
                    } else {
                        Image(systemName: "xmark").font(.title2.weight(.medium)).foregroundStyle(.secondary)
                            .accessibilityLabel(Text("Cancel"))
                    }
                }
        }
        .frame(width: 396, height: 396)
        .compositingGroup()
        .shadow(color: .black.opacity(0.2), radius: 3, y: 1)
    }

    private struct Sector: Shape {
        let angle: Double
        let span: Double

        func path(in rect: CGRect) -> Path {
            let center = CGPoint(x: rect.midX, y: rect.midY)
            let start = Angle.radians(angle - span / 2 + 0.018)
            let end = Angle.radians(angle + span / 2 - 0.018)
            var path = Path()
            path.addArc(center: center, radius: 190, startAngle: start, endAngle: end, clockwise: false)
            path.addArc(center: center, radius: 58, startAngle: end, endAngle: start, clockwise: true)
            path.closeSubpath()
            return path
        }

        func strokeBorderColor(active: Bool) -> some View {
            stroke(Color(nsColor: active ? .labelColor : .separatorColor), lineWidth: active ? 2 : 1)
        }
    }
}
