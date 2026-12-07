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
    /// Title and body of the confirmation banner.
    private let confirm: (String, String) -> Void

    init(pasteboard: NSPasteboard = .general, confirm: @escaping (String, String) -> Void) {
        self.pasteboard = pasteboard
        self.confirm = confirm
    }

    /// The system magnifier; cancelling calls nothing.
    static func sample(_ picked: @escaping @MainActor (NSColor) -> Void) {
        NSColorSampler().show { color in
            guard let color else { return }
            Task { @MainActor in picked(color) }
        }
    }

    func pick() {
        Self.sample { [weak self] picked in
            guard let color = SampledColor(picked) else { return }
            self?.record(color)
        }
    }

    /// Copies HEX at once and announces it.
    func record(_ color: SampledColor) {
        lastColor = color
        copy(color.hex, format: "HEX")
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [
                .announcement: String(localized: "Copied \(color.hex)", comment: "VoiceOver after picking a color"),
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }

    func copy(_ text: String, format: String) {
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        confirm(String(localized: "Copied as \(format)", comment: "Banner after copying a picked color"), text)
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
            ) { [weak self] in self?.copy(text, format: format) }
            copyFormat.toolTip = text
            submenu.addItem(copyFormat)
        }
        row.submenu = submenu
        items.append(row)
        return items
    }
}
