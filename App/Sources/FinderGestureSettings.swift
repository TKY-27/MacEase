import CoreGraphics
import Engine
import Foundation
import MenuCatalog

enum FinderMenuTrigger: String, Codable, Sendable {
    case off, plain, option

    init?(flags: CGEventFlags) {
        switch flags.intersection([.maskControl, .maskCommand, .maskShift, .maskAlternate, .maskSecondaryFn]) {
        case []: self = .plain
        case .maskAlternate: self = .option
        default: return nil
        }
    }
}

struct FinderGestureSettings: Codable, Equatable, Sendable {
    enum Speed: String, Codable, Sendable {
        case fast, standard, slow

        var doubleInterval: TimeInterval {
            switch self {
            case .fast: 0.2
            case .standard: 0.25
            case .slow: 0.4
            }
        }

        var holdInterval: TimeInterval {
            switch self {
            case .fast: 0.3
            case .standard: 0.4
            case .slow: 0.6
            }
        }
    }

    enum Size: String, Codable, Sendable {
        case small, standard, large

        // Even point diameters avoid AppKit frame rounding.
        var diameter: CGFloat {
            switch self {
            case .small: 286
            case .standard: 336
            case .large: 388
            }
        }

        var scale: CGFloat { diameter / 396 }
    }

    enum Slot: Codable, Hashable, Sendable {
        case automatic, empty, menu
        case entry(OperationID, String?)
        case command(HostCommand, String?)

        var isValid: Bool {
            switch self {
            case .automatic, .empty, .menu: true
            case .entry(let op, let preset):
                op != .archiveHatchExtract && op.menuEntryKeys.contains(op.menuEntryKey(preset ?? ""))
            case .command(.newFile, let preset):
                preset.map { NewFileTemplate.BuiltIn(rawValue: $0) != nil } ?? false
            case .command(let command, let preset): command != .update && preset == nil
            }
        }
    }

    var doubleSpeed = Speed.standard
    var holdSpeed = Speed.standard
    var size = Size.standard
    private var layouts: [String: [Slot]] = [:]
    static let automatic = Array(repeating: Slot.automatic, count: 6)

    subscript(kind: FileKind?) -> [Slot] {
        get { layouts[kind?.rawValue ?? "mixed"] ?? Self.automatic }
        set {
            guard newValue.count == Self.automatic.count else { return }
            layouts[kind?.rawValue ?? "mixed"] = newValue == Self.automatic ? nil : newValue
        }
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        doubleSpeed = try values.decode(Speed.self, forKey: .doubleSpeed)
        holdSpeed = try values.decode(Speed.self, forKey: .holdSpeed)
        size = try values.decode(Size.self, forKey: .size)
        layouts = try values.decode([String: [Slot]].self, forKey: .layouts)
        for (kind, layout) in layouts {
            guard kind == "mixed" || FileKind(rawValue: kind) != nil,
                layout.count == Self.automatic.count, layout.allSatisfy(\.isValid)
            else {
                throw DecodingError.dataCorruptedError(
                    forKey: .layouts, in: values, debugDescription: "Invalid radial menu assignment")
            }
        }
    }
}
