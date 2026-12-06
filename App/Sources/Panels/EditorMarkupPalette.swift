import AppKit
import Engine
import SwiftUI

/// Floating markup tools over the viewer.
struct EditorMarkupPalette: View {
    @Bindable var model: MediaEditorModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var popoverTool: MarkupTool?
    private static let itemSize = 44.0
    private static let raise = 4.0
    private static let margin = 12.0
    private static let motion = Animation.spring(response: 0.3, dampingFraction: 1)
    private static let fade = Animation.easeInOut(duration: 0.15)

    var body: some View {
        GlassEffectContainer {
            if model.markupPaletteCollapsed { pill } else { palette }
        }
        .padding(.bottom, Self.margin)
        .animation(reduceMotion ? Self.fade : Self.motion, value: model.markupPaletteCollapsed)
        .animation(reduceMotion ? nil : Self.motion, value: model.markupTool)
        .disabled(model.editingLocked)
    }

    private var palette: some View {
        VStack(spacing: 0) {
            Button {
                model.markupPaletteCollapsed = true
            } label: {
                Capsule().fill(.secondary).frame(width: 36, height: 5)
                    .frame(width: 60, height: 14)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Minimize Markup Tools (⌥⌘P)")
            .accessibilityLabel(Text("Minimize Markup Tools"))
            HStack(spacing: 2) {
                ForEach([MarkupTool.select, .pen, .marker, .pencil, .eraser], id: \.self, content: toolButton)
                rulerButton
                toolButton(.redact)
                Divider().frame(height: 28).padding(.horizontal, 6)
                MarkupColorWell(color: model.activeColor, onChange: model.setActiveColor)
                    .frame(width: Self.itemSize, height: 28)
                    .frame(width: Self.itemSize, height: Self.itemSize)
                    .help("Color")
                addMenu
            }
            .padding(.horizontal, 10)
            .padding(.bottom, 6)
        }
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 30))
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
        .glassEffect(.regular, in: Capsule())
        .help("Show Markup Tools (⌥⌘P)")
        .accessibilityLabel(Text("Show Markup Tools"))
        .accessibilityValue(Text(model.markupTool.title))
    }

    private func toolButton(_ tool: MarkupTool) -> some View {
        let active = model.markupTool == tool
        let ink = tool.ink.flatMap { model.inkStyles[$0] }
        return Button {
            if active, hasPopover(tool) {
                popoverTool = tool
            } else {
                model.markupTool = tool
            }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: tool.symbol).font(.system(size: 18, weight: .medium)).frame(height: 22)
                Capsule().fill(ink.map { Color(cgColor: $0.color.cgColor) } ?? .clear).frame(width: 16, height: 3)
            }
            .frame(width: Self.itemSize, height: Self.itemSize)
            .foregroundStyle(active ? Color.accentColor : .primary)
            .background(active ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 10))
            .offset(y: active && !reduceMotion ? -Self.raise : 0)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(tool.title) (\(String(tool.key).uppercased()))")
        .accessibilityLabel(Text(tool.title))
        .accessibilityAddTraits(active ? .isSelected : [])
        .accessibilityHint(hasPopover(tool) ? Text(hint(tool)) : Text(""))
        .popover(
            isPresented: Binding(get: { popoverTool == tool }, set: { if !$0 { popoverTool = nil } }),
            arrowEdge: .top
        ) {
            popover(tool).padding(16).frame(width: 260)
        }
    }

    private var rulerButton: some View {
        let shown = model.ruler != nil
        return Button(action: model.toggleRuler) {
            Image(systemName: "ruler").font(.system(size: 18, weight: .medium))
                .frame(width: Self.itemSize, height: Self.itemSize)
                .foregroundStyle(shown ? Color.accentColor : .primary)
                .background(shown ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Ruler (R)")
        .accessibilityLabel(Text("Ruler"))
        .accessibilityAddTraits(shown ? .isSelected : [])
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
                .background(.primary.opacity(0.1), in: Circle())
                .frame(width: Self.itemSize, height: Self.itemSize)
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(!model.canAddOverlay)
        .help(model.addOverlayUnavailableReason ?? String(localized: "Add Text or Shape (T inserts text)"))
        .accessibilityLabel(Text("Add"))
    }

    private func hasPopover(_ tool: MarkupTool) -> Bool {
        switch tool {
        case .pen, .marker, .pencil, .redact: true
        case .select: model.selectedOverlay?.mark.size != nil
        case .eraser: false
        }
    }

    private func hint(_ tool: MarkupTool) -> String {
        tool == .redact
            ? String(localized: "Click again for the redaction style")
            : String(localized: "Click again for thickness and opacity")
    }

    @ViewBuilder private func popover(_ tool: MarkupTool) -> some View {
        if tool == .redact {
            VStack(alignment: .leading, spacing: 10) {
                Picker("Redaction style", selection: $model.redactionStyle) {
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

/// The system colour well, minimal style.
struct MarkupColorWell: NSViewRepresentable {
    let color: MarkColor
    let onChange: (MarkColor) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onChange: onChange) }

    func makeNSView(context: Context) -> NSColorWell {
        let well = NSColorWell(style: .minimal)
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
