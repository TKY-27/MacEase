import AppKit
import Engine
import SwiftUI

/// Floating markup tools over the viewer.
struct EditorMarkupPalette: View {
    @Bindable var model: MediaEditorModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @State private var popoverTool: MarkupTool?
    @FocusState private var focus: Focus?
    private static let height = 74.0
    private static let margin = 12.0
    /// Viewer room the palette covers.
    static let clearance = height + margin + 8
    private static let itemSize = 44.0
    private static let gripHeight = 22.0
    private static let rowHeight = height - gripHeight
    /// Glyph tops; the edge hides the rest.
    private static let restingTop = 12.0
    private static let raisedTop = 2.0
    private static let motion = Animation.spring(response: 0.3, dampingFraction: 1)
    private static let fade = Animation.easeInOut(duration: 0.15)
    private static let shape = RoundedRectangle(cornerRadius: 28)

    private enum Focus: Hashable {
        case grip, pill, ruler, eyedropper
        case tool(MarkupTool)
        case recent(Int)
    }

    var body: some View {
        GlassEffectContainer {
            if model.markupPaletteCollapsed { pill } else { palette }
        }
        .padding(.bottom, Self.margin)
        .animation(reduceMotion ? Self.fade : Self.motion, value: model.markupPaletteCollapsed)
        .animation(reduceMotion ? nil : Self.motion, value: model.markupTool)
        .animation(reduceMotion ? nil : Self.motion, value: model.ruler == nil)
        .disabled(model.editingLocked)
        .onChange(of: focus) { _, focus in model.markupPaletteFocused = focus != nil }
        .onDisappear { model.markupPaletteFocused = false }
    }

    private var palette: some View {
        VStack(spacing: 0) {
            Button {
                model.markupPaletteCollapsed = true
            } label: {
                Capsule().fill(.secondary).frame(width: 36, height: 5)
                    .frame(width: 64, height: Self.gripHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focused($focus, equals: .grip)
            .help("Minimize Markup Tools (⌥⌘P)")
            .accessibilityLabel(Text("Minimize Markup Tools"))
            HStack(alignment: .bottom, spacing: 0) {
                symbolButton(.select)
                ForEach([MarkupTool.pen, .marker, .pencil, .eraser], id: \.self, content: glyphButton)
                rulerButton
                symbolButton(.redact)
                Divider().frame(height: 28).padding(.horizontal, 8).padding(.bottom, 12)
                MarkupColorWell(color: model.activeColor) { color in
                    model.setActiveColor(color)
                    RecentMarkColors.session.note(color)
                }
                .frame(width: 34, height: 24)
                .frame(width: Self.itemSize, height: Self.itemSize)
                .padding(.bottom, 4)
                .help("Color")
                recentColors.padding(.bottom, 4)
                eyedropper.padding(.bottom, 4)
                addMenu.padding(.bottom, 4)
            }
            .padding(.horizontal, 14)
            .frame(height: Self.rowHeight, alignment: .bottom)
        }
        .clipShape(Self.shape)
        .modifier(PaletteSurface(shape: Self.shape))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Markup Tools"))
    }

    private var pill: some View {
        Button {
            model.markupPaletteCollapsed = false
        } label: {
            HStack(spacing: 8) {
                Image(systemName: model.markupTool.symbol)
                Text(model.markupTool.title)
                Circle().fill(Color(cgColor: model.activeColor.cgColor)).frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(.primary.opacity(0.3), lineWidth: 1))
            }
            .padding(.horizontal, 16)
            .frame(height: 36)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .focused($focus, equals: .pill)
        .modifier(PaletteSurface(shape: Capsule()))
        .help("Show Markup Tools (⌥⌘P)")
        .accessibilityLabel(Text("Show Markup Tools"))
        .accessibilityValue(Text(model.markupTool.title))
    }

    private var selectsMask: Bool {
        if case .redaction = model.selectedOverlay?.mark { true } else { false }
    }

    private func choose(_ tool: MarkupTool) {
        if model.markupTool == tool || tool == .redact && selectsMask, hasPopover(tool) {
            popoverTool = tool
        } else {
            model.markupTool = tool
        }
    }

    /// These act on items, not ink.
    private func symbolButton(_ tool: MarkupTool) -> some View {
        let active = model.markupTool == tool || tool == .redact && selectsMask
        return Button {
            choose(tool)
        } label: {
            Image(systemName: tool == .redact ? model.activeRedactionStyle.symbol : tool.symbol)
                .font(.system(size: 18, weight: .medium))
                .frame(width: Self.itemSize, height: Self.itemSize)
                .foregroundStyle(active ? Color.accentColor : .primary)
                .background(active ? Color.accentColor.opacity(0.2) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .modifier(SelectionOutline(active: active))
                .overlay(alignment: .bottomTrailing) {
                    if active, hasPopover(tool) { DisclosureMark().padding(2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(PaletteButtonStyle(kind: .symbol, active: active))
        .padding(.bottom, 4)
        .focused($focus, equals: .tool(tool))
        .help(help(tool, active: active))
        .accessibilityLabel(Text(tool.title))
        .accessibilityValue(tool == .redact ? Text(model.activeRedactionStyle.title) : Text(""))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint(hasPopover(tool) ? Text(hint(tool)) : Text(""))
        .popover(isPresented: popoverBinding(tool), arrowEdge: .top) { popover(tool).padding(16).frame(width: 260) }
    }

    /// Ink tools rise from the edge.
    private func glyphButton(_ tool: MarkupTool) -> some View {
        let active = model.markupTool == tool
        let ink = tool.ink.flatMap { model.inkStyles[$0] }
        return Button {
            choose(tool)
        } label: {
            MarkupToolGlyph(
                kind: tool.ink.map { .ink($0) } ?? .eraser, color: ink.map { Color(cgColor: $0.color.cgColor) },
                highContrast: contrast == .increased
            )
            .offset(y: active ? Self.raisedTop : Self.restingTop)
            .frame(width: Self.itemSize, height: Self.rowHeight, alignment: .top)
            .modifier(SelectionOutline(active: active))
            .overlay(alignment: .topTrailing) {
                if active, hasPopover(tool) { DisclosureMark().padding(.top, 6) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PaletteButtonStyle(kind: .glyph, active: active))
        .focused($focus, equals: .tool(tool))
        .help(tool.ink.flatMap { _ in model.inkUnavailableReason } ?? help(tool, active: active))
        .accessibilityLabel(Text(tool.title))
        .accessibilityValue(ink.map { Text($0.color.title) } ?? Text(""))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint(hasPopover(tool) ? Text(hint(tool)) : Text(""))
        .popover(isPresented: popoverBinding(tool), arrowEdge: .top) { popover(tool).padding(16).frame(width: 260) }
    }

    private var rulerButton: some View {
        let shown = model.ruler != nil
        return Button(action: model.toggleRuler) {
            MarkupToolGlyph(kind: .ruler, color: nil, highContrast: contrast == .increased)
                .offset(y: shown ? Self.raisedTop : Self.restingTop)
                .frame(width: Self.itemSize, height: Self.rowHeight, alignment: .top)
                .modifier(SelectionOutline(active: shown))
                .contentShape(Rectangle())
        }
        .buttonStyle(PaletteButtonStyle(kind: .glyph, active: shown))
        .focused($focus, equals: .ruler)
        .help("Ruler (R)")
        .accessibilityLabel(Text("Ruler"))
        .accessibilityAddTraits(shown ? .isSelected : [])
    }

    /// The last eight, newest first.
    private var recentColors: some View {
        let colors = RecentMarkColors.session.colors
        return VStack(alignment: .leading, spacing: 4) {
            ForEach([0, 4], id: \.self) { start in
                HStack(spacing: 4) {
                    ForEach(Array(colors.enumerated().dropFirst(start).prefix(4)), id: \.offset) { index, color in
                        recentSwatch(color, index: index)
                    }
                }
            }
        }
        .frame(width: 4 * 14 + 3 * 4, height: Self.itemSize, alignment: .leading)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Recent Colors"))
    }

    private func recentSwatch(_ color: MarkColor, index: Int) -> some View {
        let active = color == model.activeColor
        return Button {
            model.setActiveColor(color)
            RecentMarkColors.session.use(color)
        } label: {
            Circle().fill(Color(cgColor: color.cgColor))
                .overlay(
                    Circle().strokeBorder(
                        active ? Color.accentColor : .primary.opacity(contrast == .increased ? 0.7 : 0.3),
                        lineWidth: active ? 2 : 1)
                )
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focused($focus, equals: .recent(index))
        .help(color.title)
        .accessibilityLabel(Text(color.title))
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// The menu bar's sampler.
    private var eyedropper: some View {
        Button {
            ColorSampling.sample { picked in
                let color = MarkColor(clamping: picked)
                model.setActiveColor(color)
                RecentMarkColors.session.use(color)
            }
        } label: {
            Image(systemName: "eyedropper").font(.system(size: 16, weight: .medium))
                .frame(width: 34, height: Self.itemSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(PaletteButtonStyle(kind: .symbol, active: false))
        .focused($focus, equals: .eyedropper)
        .help("Pick Color from Screen")
        .accessibilityLabel(Text("Pick Color from Screen"))
    }

    private var addMenu: some View {
        Menu {
            ForEach(MarkupInsertion.allCases, id: \.self) { insertion in
                Button {
                    model.insert(insertion)
                } label: {
                    Label(insertion.title, systemImage: insertion.symbol)
                }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 16, weight: .semibold))
                .frame(width: 30, height: 30)
                .background(.primary.opacity(contrast == .increased ? 0.25 : 0.1), in: Circle())
                .frame(width: Self.itemSize, height: Self.itemSize)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!model.canAddOverlay)
        .help(model.addOverlayUnavailableReason ?? String(localized: "Add Text, Shape or Redaction (T inserts text)"))
        .accessibilityLabel(Text("Add"))
    }

    private func popoverBinding(_ tool: MarkupTool) -> Binding<Bool> {
        Binding(get: { popoverTool == tool }, set: { if !$0 { popoverTool = nil } })
    }

    private func hasPopover(_ tool: MarkupTool) -> Bool {
        switch tool {
        case .pen, .marker, .pencil, .redact: true
        case .select: model.selectedOverlay?.mark.size != nil || selectsMask
        case .eraser: false
        }
    }

    /// Names what the next click opens.
    private func help(_ tool: MarkupTool, active: Bool) -> String {
        guard active, hasPopover(tool) else { return "\(tool.title) (\(String(tool.key).uppercased()))" }
        return tool == .redact || tool == .select && selectsMask
            ? String(localized: "\(tool.title): click for the redaction style")
            : String(localized: "\(tool.title): click for thickness and opacity")
    }

    private func hint(_ tool: MarkupTool) -> String {
        tool == .redact || tool == .select && selectsMask
            ? String(localized: "Click again for the redaction style")
            : String(localized: "Click again for thickness and opacity")
    }

    @ViewBuilder private func popover(_ tool: MarkupTool) -> some View {
        if tool == .redact || selectsMask {
            VStack(alignment: .leading, spacing: 10) {
                Picker(
                    "Redaction style",
                    selection: Binding(get: { model.activeRedactionStyle }, set: { model.setActiveRedactionStyle($0) })
                ) {
                    ForEach(RedactionStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                Text("Mosaic and blur can sometimes be partly reversed. Solid can’t.")
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } else {
            MarkupStyleControls(model: model)
        }
    }
}

/// Hover and press feedback, from pointer-down.
private struct PaletteButtonStyle: ButtonStyle {
    enum Kind { case glyph, symbol }
    let kind: Kind
    let active: Bool

    func makeBody(configuration: Configuration) -> some View {
        PaletteButtonBody(configuration: configuration, kind: kind, active: active)
    }
}

private struct PaletteButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: PaletteButtonStyle.Kind
    let active: Bool
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.isEnabled) private var enabled
    private static let lift = 2.0
    private static let pressedScale = 0.96
    private static let hoverFill = 0.06
    private static let contrastHoverFill = 0.15
    private static let reducedPressOpacity = 0.7
    private static let feedback = Animation.spring(response: 0.2, dampingFraction: 1)

    private var hovered: Bool { hovering && enabled && !active }
    /// Reduce Motion fills instead of lifting.
    private var lifts: Bool { kind == .glyph && !reduceMotion }

    var body: some View {
        configuration.label
            .background {
                if hovered, !lifts {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(.primary.opacity(contrast == .increased ? Self.contrastHoverFill : Self.hoverFill))
                }
            }
            .offset(y: hovered && lifts ? -Self.lift : 0)
            .scaleEffect(configuration.isPressed && !reduceMotion ? Self.pressedScale : 1)
            .opacity(configuration.isPressed && reduceMotion ? Self.reducedPressOpacity : 1)
            .animation(reduceMotion ? nil : Self.feedback, value: hovered)
            .animation(configuration.isPressed || reduceMotion ? nil : Self.feedback, value: configuration.isPressed)
            .onHover { hovering = $0 }
    }
}

/// The next click opens options.
private struct DisclosureMark: View {
    var body: some View {
        Image(systemName: "chevron.up")
            .font(.system(size: 8, weight: .bold))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
    }
}

/// Glass, or solid with Reduce Transparency.
private struct PaletteSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        // Glass containers hide overlays outside content.
        let outlined = content.overlay {
            if contrast == .increased {
                shape.strokeBorder(Color(nsColor: .labelColor), lineWidth: 2)
            } else if reduceTransparency {
                shape.strokeBorder(.primary.opacity(0.25), lineWidth: 1)
            }
        }
        if reduceTransparency {
            outlined.background(Color(nsColor: .windowBackgroundColor), in: shape)
        } else {
            outlined.glassEffect(.regular, in: shape)
        }
    }
}

/// Increase Contrast needs more than raising.
private struct SelectionOutline: ViewModifier {
    let active: Bool
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content.overlay {
            if active, contrast == .increased {
                RoundedRectangle(cornerRadius: 10).strokeBorder(Color(nsColor: .controlAccentColor), lineWidth: 2)
            }
        }
    }
}

/// Tool silhouettes after Markup on iPhone.
struct MarkupToolGlyph: View {
    enum Kind: Equatable {
        case ink(EditStroke.Ink)
        case eraser, ruler
    }

    let kind: Kind
    let color: Color?
    let highContrast: Bool
    private static let size = CGSize(width: 24, height: 64)
    private static let barrel = Color(white: 0.96)
    private static let wood = Color(red: 0.93, green: 0.84, blue: 0.68)
    private static let eraserCap = Color(red: 0.94, green: 0.56, blue: 0.6)
    private static let rulerFace = Color(white: 0.86)

    var body: some View {
        Canvas { context, size in
            let outline = Color.black.opacity(highContrast ? 0.75 : 0.3)
            let line = highContrast ? 1.0 : 0.75
            func draw(_ path: Path, _ fill: Color) {
                context.fill(path, with: .color(fill))
                context.stroke(path, with: .color(outline), lineWidth: line)
            }
            func polygon(_ points: [CGPoint]) -> Path {
                Path { path in
                    path.addLines(points)
                    path.closeSubpath()
                }
            }
            let ink = color ?? .black
            switch kind {
            case .ink(.pen):
                draw(Path(CGRect(x: 3, y: 22, width: 18, height: size.height - 22)), Self.barrel)
                draw(
                    polygon([
                        CGPoint(x: 3, y: 22), CGPoint(x: 10.5, y: 5), CGPoint(x: 13.5, y: 5), CGPoint(x: 21, y: 22),
                    ]), Self.barrel)
                draw(polygon([CGPoint(x: 10.5, y: 5), CGPoint(x: 12, y: 0.5), CGPoint(x: 13.5, y: 5)]), ink)
                draw(Path(CGRect(x: 3, y: 27, width: 18, height: 6)), ink)
            case .ink(.marker):
                draw(Path(CGRect(x: 3, y: 16, width: 18, height: size.height - 16)), Self.barrel)
                draw(
                    polygon([CGPoint(x: 6, y: 16), CGPoint(x: 6, y: 6), CGPoint(x: 18, y: 1), CGPoint(x: 18, y: 16)]),
                    ink)
                draw(Path(CGRect(x: 3, y: 21, width: 18, height: 7)), ink)
            case .ink(.pencil):
                draw(Path(CGRect(x: 3, y: 22, width: 18, height: size.height - 22)), Self.barrel)
                draw(
                    polygon([
                        CGPoint(x: 3, y: 22), CGPoint(x: 9.5, y: 7), CGPoint(x: 14.5, y: 7), CGPoint(x: 21, y: 22),
                    ]), Self.wood)
                draw(polygon([CGPoint(x: 9.5, y: 7), CGPoint(x: 12, y: 1), CGPoint(x: 14.5, y: 7)]), ink)
                draw(Path(CGRect(x: 3, y: 26, width: 18, height: 5)), ink)
            case .eraser:
                draw(Path(CGRect(x: 3, y: 18, width: 18, height: size.height - 18)), Self.barrel)
                draw(Path(roundedRect: CGRect(x: 3, y: 2, width: 18, height: 18), cornerRadius: 5), Self.eraserCap)
            case .ruler:
                draw(Path(CGRect(x: 1, y: 2, width: 22, height: size.height - 2)), Self.rulerFace)
                for index in 0..<12 {
                    let y = 6 + Double(index) * 4.5
                    let length = index.isMultiple(of: 2) ? 8.0 : 4.0
                    context.fill(Path(CGRect(x: 1, y: y, width: length, height: 1)), with: .color(outline))
                }
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .accessibilityHidden(true)
    }
}

/// Thickness and opacity controls.
struct MarkupStyleControls: View {
    @Bindable var model: MediaEditorModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Thickness").font(.headline)
            HStack(spacing: 6) {
                ForEach(Array(MarkSize.allCases.enumerated()), id: \.element) { index, size in
                    let active = model.activeSize == size
                    Button {
                        model.setActiveSize(size)
                    } label: {
                        Circle().fill(.primary)
                            .frame(width: 4 + Double(index) * 3.5, height: 4 + Double(index) * 3.5)
                            .frame(width: 36, height: 36)
                            .background(active ? Color.accentColor.opacity(0.25) : .clear, in: Circle())
                            .overlay(Circle().strokeBorder(active ? Color.accentColor : .clear, lineWidth: 1.5))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text(size.title))
                    .accessibilityAddTraits(active ? .isSelected : [])
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(Text("Thickness"))
            if let opacity = model.activeOpacity {
                Text("Opacity").font(.headline)
                HStack {
                    Slider(
                        value: Binding(get: { opacity }, set: { model.setActiveOpacity($0) }),
                        in: EditStroke.opacityRange
                    ) {
                        Text("Opacity")
                    }
                    .labelsHidden()
                    Text(opacity.formatted(.percent.precision(.fractionLength(0))))
                        .monospacedDigit().frame(width: 44, alignment: .trailing)
                }
            }
        }
    }
}

/// Colours used this session, newest first.
@MainActor @Observable
final class RecentMarkColors {
    static let session = RecentMarkColors()
    static let limit = 8
    /// A colour drag settles first.
    private static let settle = Duration.milliseconds(600)
    private(set) var colors: [MarkColor] = []
    private var pending: Task<Void, Never>?

    func use(_ color: MarkColor) {
        pending?.cancel()
        colors.removeAll { $0 == color }
        colors.insert(color, at: 0)
        if colors.count > Self.limit { colors.removeLast(colors.count - Self.limit) }
    }

    /// Records once the colour stops changing.
    func note(_ color: MarkColor) {
        pending?.cancel()
        pending = Task {
            do { try await Task.sleep(for: Self.settle) } catch { return }
            use(color)
        }
    }
}

/// The standard colour well and panel.
struct MarkupColorWell: NSViewRepresentable {
    let color: MarkColor
    let onChange: (MarkColor) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell(style: .default)
        well.supportsAlpha = false
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        well.setAccessibilityLabel(String(localized: "Color"))
        return well
    }

    func updateNSView(_ well: NSColorWell, context: Context) {
        context.coordinator.onChange = onChange
        let current = well.color.usingColorSpace(.sRGB).map(MarkColor.init(clamping:))
        if current != color { well.color = NSColor(srgbRed: color.red, green: color.green, blue: color.blue, alpha: 1) }
    }

    final class Coordinator: NSObject {
        var onChange: (MarkColor) -> Void

        init(onChange: @escaping (MarkColor) -> Void) { self.onChange = onChange }

        @MainActor @objc func changed(_ sender: NSColorWell) {
            guard let srgb = sender.color.usingColorSpace(.sRGB) else { return }
            onChange(MarkColor(clamping: srgb))
        }
    }
}

extension MarkColor {
    /// Wide-gamut picks clamp into sRGB.
    init(clamping color: NSColor) {
        func clamp(_ value: CGFloat) -> Double { min(max(Double(value), 0), 1) }
        self.init(red: clamp(color.redComponent), green: clamp(color.greenComponent), blue: clamp(color.blueComponent))
    }
}
