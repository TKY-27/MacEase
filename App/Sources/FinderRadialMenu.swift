import AppKit
import MenuCatalog
import SwiftUI

@MainActor
@Observable
final class FinderRadialMenu {
    private static let sixSectorPaths: [CGPath] = (0..<6).map { sectorPath(index: $0, count: 6) }

    @ObservationIgnored private let gaugeHost: NSHostingView<GaugeContent>
    @ObservationIgnored let gaugePanel: NSPanel
    @ObservationIgnored private let wheelHost: NSHostingView<WheelContent>
    @ObservationIgnored let panel: NSPanel
    @ObservationIgnored private var primaryFrame = CGRect.zero
    @ObservationIgnored private var origin = CGPoint.zero
    @ObservationIgnored private var center = CGPoint.zero
    @ObservationIgnored private var visibleFrame = CGRect.zero
    @ObservationIgnored private var scale: CGFloat = 1
    @ObservationIgnored private var gaugeToken: UInt64 = 0
    @ObservationIgnored private var wheelToken: UInt64 = 0
    private(set) var expansionAnchor = UnitPoint.center
    private(set) var armed = false
    private(set) var nodes = [MenuNode?]()
    private(set) var highlighted: Int?
    var isOpen: Bool { !nodes.isEmpty }
    var selection: MenuNode? {
        highlighted.flatMap { nodes.indices.contains($0) ? nodes[$0] : nil }
    }

    init() {
        let gaugeHost = Self.configureHost(NSHostingView(rootView: GaugeContent(active: nil)))
        self.gaugeHost = gaugeHost
        gaugePanel = Self.makePanel(content: gaugeHost)
        let wheelHost = Self.configureHost(NSHostingView(rootView: WheelContent(active: nil)))
        self.wheelHost = wheelHost
        panel = Self.makePanel(content: wheelHost)
    }

    func begin(at point: CGPoint, start: TimeInterval, duration: TimeInterval) {
        hideWheel()
        resetState()
        let screens = NSScreen.screens
        guard let primary = screens.first else { return }
        primaryFrame = primary.frame
        origin = FinderContextClickMonitor.screenPoint(point, primary: primaryFrame)
        let screen = screens.first { $0.frame.contains(origin) } ?? primary
        visibleFrame = screen.visibleFrame
        let frame = Self.frame(center: CGPoint(x: origin.x, y: origin.y - 20), radius: 16, in: visibleFrame)
        Self.place(gaugePanel, at: frame)
        gaugeToken &+= 1
        gaugeHost.rootView = GaugeContent(
            active: GaugePresentation(start: start, duration: duration, token: gaugeToken))
        gaugePanel.orderFrontRegardless()
    }

    func open(_ choices: [MenuNode?], size: FinderGestureSettings.Size) {
        guard !visibleFrame.isEmpty else { return }
        let diameter = Self.liveDiameter(for: size, in: visibleFrame)
        guard diameter > 0 else { return }
        hideGauge()
        let targetFrame = Self.frame(center: origin, radius: diameter / 2, in: visibleFrame)
        Self.place(panel, at: targetFrame)
        let frame = panel.frame
        guard frame.width > 0, frame.height > 0 else { return }
        scale = min(frame.width, frame.height) / 396
        center = CGPoint(x: frame.midX, y: frame.midY)
        let nextAnchor = Self.expansionAnchor(origin: origin, in: frame)
        if expansionAnchor != nextAnchor { expansionAnchor = nextAnchor }
        let nextArmed = hypot(origin.x - center.x, origin.y - center.y) < 58 * scale
        if armed != nextArmed { armed = nextArmed }
        if highlighted != nil { highlighted = nil }
        nodes = choices
        wheelToken &+= 1
        wheelHost.rootView = WheelContent(
            active: WheelPresentation(menu: self, scale: scale, token: wheelToken))
        panel.orderFrontRegardless()
    }

    static func liveDiameter(for size: FinderGestureSettings.Size, in bounds: CGRect) -> CGFloat {
        max(0, min(size.diameter, floor(min(bounds.width, bounds.height))))
    }

    static func liveScale(for size: FinderGestureSettings.Size, in bounds: CGRect) -> CGFloat {
        liveDiameter(for: size, in: bounds) / 396
    }

    static func expansionAnchor(origin: CGPoint, in frame: CGRect) -> UnitPoint {
        guard frame.width > 0, frame.height > 0 else { return .center }
        let x = min(max((origin.x - frame.minX) / frame.width, 0), 1)
        let y = min(max((frame.maxY - origin.y) / frame.height, 0), 1)
        return UnitPoint(x: x, y: y)
    }

    static func frame(center: CGPoint, radius: CGFloat, in bounds: CGRect) -> CGRect {
        let diameter = 2 * radius
        return CGRect(
            x: min(max(center.x - radius, bounds.minX), bounds.maxX - diameter),
            y: min(max(center.y - radius, bounds.minY), bounds.maxY - diameter),
            width: diameter, height: diameter)
    }

    func move(to point: CGPoint) {
        guard !primaryFrame.isEmpty, scale > 0 else { return }
        let location = FinderContextClickMonitor.screenPoint(point, primary: primaryFrame)
        let x = (location.x - center.x) / scale
        let y = (center.y - location.y) / scale
        if !armed, hypot(x, y) < 58 { armed = true }
        let next = Self.highlight(
            x: x, y: y, travel: hypot(location.x - origin.x, location.y - origin.y) / scale,
            armed: armed, nodes: nodes)
        if highlighted != next { highlighted = next }
    }

    static func highlight(x: CGFloat, y: CGFloat, travel: CGFloat, armed: Bool, nodes: [MenuNode?]) -> Int? {
        guard armed, travel >= 58, let index = segment(x: x, y: y, count: nodes.count), nodes[index] != nil
        else { return nil }
        return index
    }

    static func segment(x: CGFloat, y: CGFloat, count: Int) -> Int? {
        let radius = hypot(x, y)
        guard count > 0, (58...190).contains(radius) else { return nil }
        let span = 2 * CGFloat.pi / CGFloat(count)
        let angle = atan2(x, -y)
        let rounded = (angle / span).rounded()
        let offset = abs(angle - rounded * span)
        let half = span / 2 - 0.018
        guard offset < half else { return nil }
        let index = (Int(rounded) + count) % count
        // Rounded corners only clip near the edges.
        if (64...175).contains(radius) || offset <= half - 0.1 { return index }
        let path = count == 6 ? sixSectorPaths[index] : sectorPath(index: index, count: count)
        return path.contains(CGPoint(x: x, y: y)) ? index : nil
    }

    private static func sectorPath(index: Int, count: Int) -> CGPath {
        Sector(index: index, count: count)
            .path(in: CGRect(x: -198, y: -198, width: 396, height: 396))
            .cgPath
    }

    func close() {
        hideGauge()
        hideWheel()
        resetState()
    }

    private func hideGauge() {
        gaugePanel.orderOut(nil)
        if gaugeHost.rootView.active != nil {
            gaugeHost.rootView = GaugeContent(active: nil)
            gaugeHost.layoutSubtreeIfNeeded()
        }
    }

    private func hideWheel() {
        panel.orderOut(nil)
        if wheelHost.rootView.active != nil {
            wheelHost.rootView = WheelContent(active: nil)
            wheelHost.layoutSubtreeIfNeeded()
        }
    }

    private func resetState() {
        if !nodes.isEmpty { nodes = [] }
        if highlighted != nil { highlighted = nil }
        if armed { armed = false }
        if expansionAnchor != .center { expansionAnchor = .center }
    }

    private static func place(_ panel: NSPanel, at frame: CGRect) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if panel.frame.size == frame.size {
            panel.setFrameOrigin(frame.origin)
        } else {
            panel.setFrame(frame, display: false)
        }
        CATransaction.commit()
    }

    private static func configureHost<Content: View>(_ host: NSHostingView<Content>) -> NSHostingView<Content> {
        host.sizingOptions = []
        host.sceneBridgingOptions = []
        host.safeAreaRegions = []
        host.wantsLayer = true
        return host
    }

    private static func makePanel(content: NSView) -> NSPanel {
        let panel = RadialPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.level = .popUpMenu
        panel.collectionBehavior = [.moveToActiveSpace, .transient, .fullScreenAuxiliary, .ignoresCycle]
        panel.animationBehavior = .none
        let container = NSView()
        container.wantsLayer = true
        content.frame = container.bounds
        content.autoresizingMask = [.width, .height]
        container.addSubview(content)
        panel.contentView = container
        container.layer?.isOpaque = false
        container.layer?.backgroundColor = NSColor.clear.cgColor
        content.layer?.isOpaque = false
        content.layer?.backgroundColor = NSColor.clear.cgColor
        return panel
    }

    private final class RadialPanel: NSPanel {
        override var canBecomeKey: Bool { false }
        override var canBecomeMain: Bool { false }
    }

    private struct GaugePresentation {
        let start: TimeInterval
        let duration: TimeInterval
        let token: UInt64
    }

    private struct GaugeContent: View {
        let active: GaugePresentation?

        var body: some View {
            Group {
                if let active {
                    HoldGauge(start: active.start, duration: active.duration)
                        .id(active.token)
                }
            }
            .containerBackground(.clear, for: .window)
        }
    }

    private struct WheelPresentation {
        weak var menu: FinderRadialMenu?
        let scale: CGFloat
        let token: UInt64
    }

    private struct WheelContent: View {
        let active: WheelPresentation?

        var body: some View {
            Group {
                if let active, let menu = active.menu {
                    LiveRadialChoices(menu: menu, scale: active.scale)
                        .id(active.token)
                }
            }
            .containerBackground(.clear, for: .window)
        }
    }
}

private struct HoldGauge: View {
    private let remaining: TimeInterval
    @State private var progress: Double

    init(start: TimeInterval, duration: TimeInterval) {
        let elapsed = ProcessInfo.processInfo.systemUptime - start
        remaining = max(0, duration - elapsed)
        _progress = State(initialValue: min(1, max(0, elapsed / duration)))
    }

    var body: some View {
        ZStack {
            Circle().stroke(.primary.opacity(0.15), lineWidth: 2.5)
            Circle().trim(from: 0, to: progress)
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
        .padding(5)
        .frame(width: 26, height: 26)
        .modifier(WheelGlass(shape: Circle()))
        .background { CastShadow(shape: Circle(), radius: 1.5) }
        .frame(width: 32, height: 32)
        .environment(\.appearsActive, true)
        .onAppear { withAnimation(.linear(duration: remaining)) { progress = 1 } }
    }
}

private struct LiveRadialChoices: View {
    let menu: FinderRadialMenu
    let scale: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expanded = false

    var body: some View {
        RadialChoices(
            nodes: menu.nodes, highlighted: menu.highlighted, armed: menu.armed, labelOpacity: expanded ? 1 : 0
        )
        .scaleEffect(scale)
        .frame(width: 396 * scale, height: 396 * scale)
        .scaleEffect(expanded || reduceMotion ? 1 : 0.12, anchor: menu.expansionAnchor)
        // The panel never becomes key.
        .environment(\.appearsActive, true)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.12) : .spring(duration: 0.28, bounce: 0.15)) {
                expanded = true
            }
        }
    }
}

struct RadialChoices: View {
    let nodes: [MenuNode?]
    let highlighted: Int?
    var armed = true
    var labelOpacity = 1.0

    var body: some View {
        ZStack {
            GlassEffectContainer(spacing: 0) {
                ZStack {
                    ZStack {
                        ForEach(nodes.indices, id: \.self) { index in
                            label(at: index).opacity(highlighted == index ? 0 : 1)
                        }
                    }
                    .opacity(armed ? labelOpacity : labelOpacity * 0.45)
                    .frame(width: 396, height: 396)
                    .modifier(WheelGlass(shape: Silhouette(count: nodes.count, includesHub: false)))
                    // Swapping text must not replace the glass.
                    ZStack { if armed { hub } }
                        .opacity(labelOpacity)
                        .frame(width: 98, height: 98)
                        .modifier(WheelGlass(shape: Circle()))
                }
            }
            if !armed {
                Text("Start here").font(.system(size: 15, weight: .semibold))
                    .multilineTextAlignment(.center).minimumScaleFactor(0.75).frame(width: 82)
                    .modifier(ActiveSurface(shape: Circle()))
                    .frame(width: 98, height: 98)
                    .opacity(labelOpacity)
            } else if let highlighted, nodes.indices.contains(highlighted) {
                label(at: highlighted)
                    .modifier(ActiveSurface(shape: Sector(index: highlighted, count: nodes.count)))
                    .opacity(labelOpacity)
            }
        }
        .frame(width: 396, height: 396)
        .background { CastShadow(shape: Silhouette(count: nodes.count), radius: 4) }
    }

    private func label(at index: Int) -> some View {
        let angle = Sector(index: index, count: nodes.count).angle
        return label(nodes[index]).offset(x: cos(angle) * 127, y: sin(angle) * 127)
    }

    private func label(_ node: MenuNode?) -> some View {
        VStack(spacing: 4) {
            if let node {
                ChoiceTitle(label: node.label, size: 16)
                if case .submenu = node {
                    Image(systemName: "chevron.right").font(.system(size: 11, weight: .bold)).opacity(0.6)
                }
            } else {
                Text(verbatim: "–").foregroundStyle(.tertiary)
            }
        }
        .frame(width: 98, height: 78)
    }

    @ViewBuilder private var hub: some View {
        if let highlighted, nodes.indices.contains(highlighted), let selection = nodes[highlighted] {
            ChoiceTitle(label: selection.label, size: 15).frame(width: 78, height: 66)
        } else {
            VStack(spacing: 4) {
                Image(systemName: "xmark").font(.system(size: 19, weight: .semibold)).accessibilityHidden(true)
                Text("Cancel").font(.system(size: 13, weight: .medium))
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            .foregroundStyle(.secondary)
            .frame(width: 82)
        }
    }
}

/// Sets a pinned preset below its group.
private struct ChoiceTitle: View {
    let label: String
    let size: CGFloat

    var body: some View {
        let parts = label.components(separatedBy: " › ")
        VStack(spacing: 1) {
            if parts.count > 1 {
                Text(verbatim: parts.dropLast().joined(separator: " › "))
                    .font(.system(size: 12, weight: .medium)).lineLimit(2).opacity(0.75)
            }
            Text(verbatim: parts.last ?? label).font(.system(size: size, weight: .semibold)).lineLimit(4)
        }
        .multilineTextAlignment(.center)
        .minimumScaleFactor(0.75)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
    }
}

/// Glass, or solid with Reduce Transparency.
private struct WheelGlass<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        // Glass containers hide overlays outside content.
        let outlined = content.overlay {
            if contrast == .increased {
                shape.stroke(Color(nsColor: .labelColor), lineWidth: 1.5)
            } else if reduceTransparency {
                shape.stroke(Color(nsColor: .separatorColor), lineWidth: 1)
            }
        }
        if reduceTransparency {
            outlined.background(Color(nsColor: .windowBackgroundColor), in: shape)
        } else {
            outlined.glassEffect(.regular, in: shape)
        }
    }
}

/// Solid accent, since inactive glass tints gray.
private struct ActiveSurface<S: Shape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        ZStack {
            shape.fill(Color(nsColor: .selectedContentBackgroundColor)).opacity(reduceTransparency ? 1 : 0.9)
            if contrast == .increased { shape.stroke(Color(nsColor: .labelColor), lineWidth: 3) }
            content.foregroundStyle(Color(nsColor: .selectedMenuItemTextColor))
        }
    }
}

/// Darkens around the glass, never behind it.
private struct CastShadow<S: Shape>: View {
    let shape: S
    let radius: CGFloat

    var body: some View {
        shape.fill(.black)
            .shadow(color: .black.opacity(0.28), radius: radius, y: radius / 3)
            .overlay { shape.fill(.black).blendMode(.destinationOut) }
            .compositingGroup()
            .accessibilityHidden(true)
    }
}

private struct Silhouette: Shape {
    let count: Int
    var includesHub = true

    func path(in rect: CGRect) -> Path {
        var path = Path()
        if includesHub {
            path.addEllipse(in: CGRect(x: rect.midX - 49, y: rect.midY - 49, width: 98, height: 98))
        }
        for index in 0..<count { path.addPath(Sector(index: index, count: count).path(in: rect)) }
        return path
    }
}

/// Matches `FinderRadialMenu.segment`, with rounded corners.
private struct Sector: Shape {
    let angle: Double
    private let half: Double

    init(index: Int, count: Int) {
        let span = 2 * Double.pi / Double(max(1, count))
        angle = Double(index) * span - .pi / 2
        half = span / 2 - 0.018
    }

    func path(in rect: CGRect) -> Path {
        let rim = (radius: 190.0, corner: 14.0)
        let bore = (radius: 58.0, corner: 6.0)
        let outer = half - asin(rim.corner / (rim.radius - rim.corner))
        let inner = half - asin(bore.corner / (bore.radius + bore.corner))
        let center = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        func arc(_ center: CGPoint, _ radius: Double, _ start: Double, _ end: Double) {
            path.addArc(
                center: center, radius: radius, startAngle: .radians(angle + start), endAngle: .radians(angle + end),
                clockwise: start > end)
        }
        func point(_ radius: Double, _ offset: Double) -> CGPoint {
            CGPoint(x: center.x + cos(angle + offset) * radius, y: center.y + sin(angle + offset) * radius)
        }
        arc(center, rim.radius, -outer, outer)
        arc(point(rim.radius - rim.corner, outer), rim.corner, outer, half + .pi / 2)
        arc(point(bore.radius + bore.corner, inner), bore.corner, half + .pi / 2, inner + .pi)
        arc(center, bore.radius, inner, -inner)
        arc(point(bore.radius + bore.corner, -inner), bore.corner, .pi - inner, 1.5 * .pi - half)
        arc(point(rim.radius - rim.corner, -outer), rim.corner, -half - .pi / 2, -outer)
        path.closeSubpath()
        return path
    }
}
