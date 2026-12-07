import Foundation
import ImageIO

/// How each listed field is validated.
enum InheritedValue {
    case text
    case date
    case zone
    case digits
    case ratio
    case signedRatio
    case latitude, longitude
    case location
    case flash
    case whole(ClosedRange<Int>)
    case wholeList(ClosedRange<Int>)
    case choice(Set<String>)

    static let longestText = 64
    private static let longestList = 4
    private static let truth: InheritedValue = .choice(["True", "False"])
    private static let flashParts: [String: InheritedValue] = [
        "Fired": truth, "Function": truth, "RedEyeMode": truth, "Return": .whole(0...3), "Mode": .whole(0...3),
    ]

    /// Scalar text re-serialised, or `nil`.
    func text(_ text: String) -> String? {
        switch self {
        case .text: Self.plain(text)
        case .date: Self.date(text)
        case .zone: Self.zone(text)
        case .digits: text.wholeMatch(of: /\d{1,9}/).flatMap { Self.digits($0.output) }
        case .ratio: Self.ratio(text, signed: false)
        case .signedRatio: Self.ratio(text, signed: true)
        case .latitude: Self.coordinate(text, directions: "NS", limit: 90)
        case .longitude: Self.coordinate(text, directions: "EW", limit: 180)
        case .location: Self.location(text)
        case .whole(let range):
            text.wholeMatch(of: /\d{1,9}/).flatMap { Int($0.output) }.flatMap { range.contains($0) ? String($0) : nil }
        case .choice(let values): values.contains(text) ? text : nil
        case .wholeList, .flash: nil
        }
    }

    /// An XMP value rebuilt from parsed parts.
    func rebuilt(_ value: CFTypeRef, type: CGImageMetadataType) -> (CGImageMetadataType, CFTypeRef)? {
        switch self {
        case .wholeList(let range):
            guard type == .arrayOrdered || type == .arrayUnordered, let entries = value as? [Any],
                (1...Self.longestList).contains(entries.count)
            else { return nil }
            let numbers = entries.compactMap { Self.nestedText($0).flatMap(InheritedValue.whole(range).text) }
            return numbers.count == entries.count ? (.arrayOrdered, numbers as CFArray) : nil
        case .flash:
            guard type == .structure, let parts = value as? [String: Any], !parts.isEmpty else { return nil }
            var rebuilt: [String: String] = [:]
            for (name, part) in parts {
                guard let field = Self.flashParts[name], let text = Self.nestedText(part).flatMap(field.text) else {
                    return nil
                }
                rebuilt[name] = text
            }
            return (.structure, rebuilt as CFDictionary)
        default:
            guard type == .string, let canonical = (value as? String).flatMap(self.text) else { return nil }
            return (.string, canonical as CFString)
        }
    }

    /// CF collection casts do not check elements.
    private static func nestedText(_ entry: Any) -> String? {
        guard CFGetTypeID(entry as CFTypeRef) == CGImageMetadataTagGetTypeID(),
            case let tag as CGImageMetadataTag = entry
        else { return nil }
        return CGImageMetadataTagCopyValue(tag) as? String
    }

    // MARK: Parsers

    /// A camera or lens name, in NFC.
    private static func plain(_ text: String) -> String? {
        let name = text.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        let letters: Set<Unicode.GeneralCategory> = [
            .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber,
        ]
        let punctuation = Set(" .,-_+()/#&'".unicodeScalars)
        // Scalars, since one character can hold thousands.
        guard (1...longestText).contains(name.unicodeScalars.count),
            name.unicodeScalars.allSatisfy({ scalar in
                punctuation.contains(scalar)
                    || letters.contains(scalar.properties.generalCategory)
                        && !scalar.properties.isDefaultIgnorableCodePoint
            }),
            !name.split(separator: " ").contains(where: isPath)
        else { return nil }
        return name
    }

    /// Lens names hold one slash: `f/2.8`.
    private static func isPath(_ word: Substring) -> Bool {
        let slashes = word.unicodeScalars.filter { $0 == "/" }.count
        return slashes > 1 || word.unicodeScalars.first == "/"
            || slashes == 1 && word.contains(/\.[A-Za-z][A-Za-z0-9]{0,4}$/)
    }

    private static func days(in month: Int, year: Int) -> Int {
        switch month {
        case 2: year.isMultiple(of: 400) || (year.isMultiple(of: 4) && !year.isMultiple(of: 100)) ? 29 : 28
        case 4, 6, 9, 11: 30
        default: 31
        }
    }

    /// ISO 8601 at any precision, or EXIF.
    private static func date(_ text: String) -> String? {
        if let exif = text.wholeMatch(of: /(\d{4}):(\d{2}):(\d{2}) (\d{2}):(\d{2}):(\d{2})/) {
            let parts = [exif.1, exif.2, exif.3, exif.4, exif.5, exif.6].compactMap { Int($0) }
            let ranges = [1...9999, 1...12, 1...31, 0...23, 0...59, 0...59]
            guard parts.count == ranges.count, zip(parts, ranges).allSatisfy({ $1.contains($0) }) else { return nil }
            guard parts[2] <= days(in: parts[1], year: parts[0]) else { return nil }
            let padded = zip(parts, [4, 2, 2, 2, 2, 2]).map { Self.padded($0, width: $1) }
            return padded[0...2].joined(separator: ":") + " " + padded[3...5].joined(separator: ":")
        }
        let pattern =
            #/
            (\d{4}) (?: -(\d{2}) (?: -(\d{2}) (?: T(\d{2}):(\d{2}) (?: :(\d{2}) (?:\.(\d{1,9}))? )?
            (Z|[+-]\d{2}:?\d{2})? )? )? )?
            /#
        guard let match = text.wholeMatch(of: pattern), let year = Int(match.1), year > 0 else { return nil }
        var result = padded(year, width: 4)
        let parts: [(Substring?, ClosedRange<Int>, String)] = [
            (match.2, 1...12, "-"), (match.3, 1...days(in: match.2.flatMap { Int($0) } ?? 1, year: year), "-"),
            (match.4, 0...23, "T"), (match.5, 0...59, ":"),
            (match.6, 0...59, ":"),
        ]
        for (part, range, separator) in parts {
            guard let part else { break }
            guard let number = Int(part), range.contains(number) else { return nil }
            result += separator + padded(number, width: 2)
        }
        if let fraction = match.7 {
            guard let digits = digits(fraction) else { return nil }
            result += "." + digits
        }
        if let offset = match.8 {
            guard let zone = zone(String(offset)) else { return nil }
            result += zone
        }
        return result
    }

    private static func zone(_ text: String) -> String? {
        if text == "Z" { return text }
        guard let match = text.wholeMatch(of: /([+-])(\d{2})(:?)(\d{2})/), let hours = Int(match.2),
            (0...14).contains(hours), let minutes = Int(match.4), (0...59).contains(minutes)
        else { return nil }
        return String(match.1) + padded(hours, width: 2) + match.3 + padded(minutes, width: 2)
    }

    /// Rational, decimal or whole.
    private static func ratio(_ text: String, signed: Bool) -> String? {
        guard let match = text.wholeMatch(of: /(-?)(\d{1,10})(?:\/(\d{1,10})|\.(\d{1,10}))?/),
            signed || match.1.isEmpty, let whole = Int(match.2)
        else { return nil }
        let leading = String(match.1) + String(whole)
        if let denominator = match.3 {
            guard let value = Int(denominator), value > 0 else { return nil }
            return leading + "/" + String(value)
        }
        guard let fraction = match.4 else { return leading }
        return digits(fraction).map { leading + "." + $0 }
    }

    /// XMP GPS form: degrees, minutes, reference.
    private static func coordinate(_ text: String, directions: String, limit: Int) -> String? {
        guard let match = text.wholeMatch(of: /(\d{1,3}),(\d{1,2})(?:,(\d{1,2})|\.(\d{1,10}))?([NSEW])/),
            directions.contains(match.5), let degrees = Int(match.1), degrees <= limit,
            let minutes = Int(match.2), minutes < 60
        else { return nil }
        if degrees == limit {
            guard minutes == 0, [match.3, match.4].compactMap({ $0 }).allSatisfy({ Int($0) == 0 }) else { return nil }
        }
        var result = "\(degrees),\(minutes)"
        if let seconds = match.3 {
            guard let value = Int(seconds), value < 60 else { return nil }
            result += ",\(value)"
        } else if let fraction = match.4 {
            guard let digits = digits(fraction) else { return nil }
            result += "." + digits
        }
        return result + match.5
    }

    /// ISO 6709 latitude, longitude and altitude.
    private static func location(_ text: String) -> String? {
        let pattern =
            #/
            ([+-]\d{2}(?:\.\d{1,10})?) ([+-]\d{3}(?:\.\d{1,10})?) ([+-]\d{1,5}(?:\.\d{1,10})?)?
            (?:CRS[A-Za-z0-9]{1,16})? \/
            /#
        guard let match = text.wholeMatch(of: pattern),
            let latitude = signedDecimal(match.1, limit: 90), let longitude = signedDecimal(match.2, limit: 180)
        else { return nil }
        guard let altitude = match.3 else { return latitude + longitude + "/" }
        return signedDecimal(altitude, limit: 99_999).map { latitude + longitude + $0 + "/" }
    }

    private static func signedDecimal(_ text: Substring, limit: Double) -> String? {
        guard let match = text.wholeMatch(of: /([+-])(\d+)(?:\.(\d+))?/), let whole = Int(match.2),
            let value = Double(text), abs(value) <= limit
        else { return nil }
        let leading = String(match.1) + padded(whole, width: match.2.count)
        guard let fraction = match.3 else { return leading }
        return digits(fraction).map { leading + "." + $0 }
    }

    /// Digits re-serialised with their leading zeros.
    private static func digits(_ text: Substring) -> String? {
        Int(text).map { padded($0, width: text.count) }
    }

    private static func padded(_ number: Int, width: Int) -> String {
        let digits = String(number)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }
}
