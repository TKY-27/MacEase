import AppKit

/// 8-bit sRGB with text forms.
struct SampledColor: Equatable {
    let red: Int
    let green: Int
    let blue: Int

    /// Wide-gamut colours clamp into sRGB.
    init?(_ color: NSColor) {
        guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(max(Double(value), 0), 1) * 255).rounded()) }
        self.init(red: byte(srgb.redComponent), green: byte(srgb.greenComponent), blue: byte(srgb.blueComponent))
    }

    init(red: Int, green: Int, blue: Int) {
        self.red = red
        self.green = green
        self.blue = blue
    }

    var hex: String { String(format: "#%02X%02X%02X", red, green, blue) }

    var rgb: String { "rgb(\(red), \(green), \(blue))" }

    var hsl: String {
        let channels = [red, green, blue].map { Double($0) / 255 }
        let maximum = channels.max() ?? 0
        let minimum = channels.min() ?? 0
        let lightness = (maximum + minimum) / 2
        let chroma = maximum - minimum
        guard chroma > 0 else { return "hsl(0, 0%, \(Int((lightness * 100).rounded()))%)" }
        let saturation = chroma / (1 - abs(2 * lightness - 1))
        let (r, g, b) = (channels[0], channels[1], channels[2])
        let sector =
            switch maximum {
            case r: (g - b) / chroma
            case g: (b - r) / chroma + 2
            default: (r - g) / chroma + 4
            }
        let hue = (sector * 60).truncatingRemainder(dividingBy: 360)
        return
            "hsl(\(Int((hue < 0 ? hue + 360 : hue).rounded()) % 360), \(Int((saturation * 100).rounded()))%, \(Int((lightness * 100).rounded()))%)"
    }

    var nsColor: NSColor {
        NSColor(srgbRed: Double(red) / 255, green: Double(green) / 255, blue: Double(blue) / 255, alpha: 1)
    }
}

/// Menu bar colour picks, kept until quit.
@MainActor
final class ColorSampling {
    private(set) var lastColor: SampledColor?
    private let pasteboard: NSPasteboard

    init(pasteboard: NSPasteboard = .general) { self.pasteboard = pasteboard }

    func pick() {
        NSColorSampler().show { [weak self] picked in
            guard let picked, let color = SampledColor(picked) else { return }
            Task { @MainActor in self?.record(color) }
        }
    }

    /// Copies HEX at once and announces it.
    func record(_ color: SampledColor) {
        lastColor = color
        copy(color.hex)
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [
                .announcement: String(localized: "Copied \(color.hex)", comment: "VoiceOver after picking a color"),
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }

    func copy(_ text: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    func menuItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = [
            ClosureMenuItem(title: String(localized: "Pick Color from Screen", comment: "Menu bar item")) {
                [weak self] in self?.pick()
            }
        ]
        guard let color = lastColor else { return items }
        let row = NSMenuItem(
            title: String(localized: "Last Color: \(color.hex)", comment: "Menu bar picked color"), action: nil,
            keyEquivalent: "")
        row.image = NSImage(size: NSSize(width: 14, height: 14), flipped: false) { rect in
            color.nsColor.setFill()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).fill()
            NSColor.separatorColor.setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).stroke()
            return true
        }
        let submenu = NSMenu()
        for (format, text) in [("HEX", color.hex), ("RGB", color.rgb), ("HSL", color.hsl)] {
            let copyFormat = ClosureMenuItem(
                title: String(localized: "Copy as \(format)", comment: "Menu bar color format")
            ) { [weak self] in self?.copy(text) }
            copyFormat.toolTip = text
            submenu.addItem(copyFormat)
        }
        row.submenu = submenu
        items.append(row)
        return items
    }
}
